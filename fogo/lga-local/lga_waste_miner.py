"""Fetch council reports and convert them to page-marked Markdown with in-process Docling."""

import argparse
import csv
import fcntl
import hashlib
import json
import os
import re
import time
import heapq
from itertools import count
import multiprocessing
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor, as_completed
from concurrent.futures.process import BrokenProcessPool
from datetime import datetime, timezone
from pathlib import Path
from threading import BoundedSemaphore, Event, Lock, local
from urllib.parse import unquote, urldefrag, urljoin, urlsplit

import httpx
from bs4 import BeautifulSoup


USER_AGENT = "LgaWasteMiner/1.0 (research crawler for Australian council reports)"
MAX_PAGES = 200
MAX_DEPTH = 2
RETRIES = 2  # Extra attempts after a dropped connection, timeout, 429 or 5xx.
RETRY_DELAY = 5  # Seconds; grows with each attempt.
RETRY_STATUS = {429, 500, 502, 503, 504}
DEFAULT_QUEUE_SIZE = 0  # 0 = no limit: crawling never waits for conversion.
DEFAULT_WORKERS = 2   # Each worker loads its own copy of the models (~3 GB standard, ~7 GB for a 3B VLM).
DEFAULT_COUNCIL_WORKERS = 4
DEFAULT_PIPELINE = os.environ.get("DOCLING_PIPELINE", "standard")
DEFAULT_VLM_MODEL = os.environ.get("DOCLING_VLM_MODEL", "nanonets")
DEFAULT_THREADS = 8
DEFAULT_BATCH_SIZE = 16
ANNUAL = r"(?<![A-Za-z])annual[\s_-]*reports?(?![A-Za-z])"
FOLLOW = re.compile(
    rf"{ANNUAL}|\bcorporate[\s_-]*documents\b|\bpublications\b|\bpast[\s_-]*reports\b",
    re.I,
)
# Document types to download. Newsletters are kept for their waste-service news.
REPORT = re.compile(
    rf"{ANNUAL}|(?<![A-Za-z])(?:operational[\s_-]*plans?|delivery[\s_-]*programs?|newsletters?)(?![A-Za-z])",
    re.I,
)
YEAR = re.compile(
    r"(?<![^\W_])FY[\s_-]*(?P<fy>\d{4}|\d{2})(?!\d)"
    r"|(?<!\d)(?P<start>(?:19|20)\d{2})(?:\s*[-/–—]\s*(?P<end>\d{4}|\d{2}))?(?!\d)",
    re.I,
)
SHORT_REPORT = re.compile(
    rf"(?<![^\W_])AR[\s_-]*(?:{YEAR.pattern})(?!\d)", re.I
)
FINANCIAL = re.compile(
    r"financial[\s_-]*(?:statements?|reports?)|audited|auditor|"
    r"(?:general|special)[\s_-]*purpose[\s_-]*financial|special[\s_-]*schedules|"
    r"\bbudgets?\b|long[\s_–—-]*term[\s_-]*financial[\s_-]*plans?",
    re.I,
)
# A single PDF that bundles the annual report with its financial statements is
# still an annual report, so it is kept. A separate financial volume is not.
COMBINED = re.compile(
    rf"{ANNUAL}.*?(?:&|\+|\band\b|\bincl(?:uding|udes|\.)?\b|\bincorporating\b|\bwith\b|\bplus\b)"
    r"[\s(\[-]*(?:the\s+)?(?:audited\s+)?(?:annual\s+)?(?:general\s+purpose\s+)?"
    r"financial\s+(?:statements?|reports?|accounts?)",
    re.I,
)
PAGE_MARKER = re.compile(r"^<!-- page: \d+ -->$", re.M)
DOCUMENT_ROUTE = re.compile(r"/documents/\d+/[^/]+/?$", re.I)
HEADINGS = ("h1", "h2", "h3", "h4", "h5", "h6")


def parse_year(text):
    match = YEAR.search(text)
    if not match:
        return None
    if fy := match["fy"]:
        return str(int(fy) + (2000 if len(fy) == 2 else 0) - 1)
    if end := match["end"]:
        return f"{match['start']}-{end[-2:]}"
    return match["start"]


def is_combined_report(*labels):
    return any(COMBINED.search(re.sub(r"[_-]+", " ", label)) for label in labels)


def classify_pdf(link_text, filename, heading, annual_page):
    if not is_combined_report(link_text, filename):
        for value in (link_text, filename, heading):
            if FINANCIAL.search(value.replace("_", " ")):
                return None, None, f"financial: {value!r}"

    labels = (link_text, filename)
    if not annual_page and not any(
        REPORT.search(label.replace("_", " ")) or SHORT_REPORT.search(label) for label in labels
    ):
        return None, None, "no annual-report context or matching PDF label"

    for source, value in (("link_text", link_text), ("filename", filename), ("heading", heading)):
        if year := parse_year(value):
            reason = f"year {year} starts before 2010 ({source})" if int(year[:4]) < 2010 else None
            return year, source, reason
    return None, "content", None


def content_year(markdown):
    opening = PAGE_MARKER.split(markdown, maxsplit=4)[1:4]
    # A report title is a better candidate than a date in a copyright line or footer.
    for page in opening:
        for line in page.splitlines():
            if REPORT.search(line) and (year := parse_year(line)):
                return year
    return parse_year("\n".join(opening))


# Short names for the VLM specs in docling.datamodel.vlm_model_specs. Any spec name
# from that module also works, e.g. --vlm-model NANONETS_OCR2_TRANSFORMERS.
VLM_MODELS = {
    "nanonets": "NANONETS_OCR2_MLX",          # Nanonets-OCR2 3B, Apple Silicon
    "qwen": "QWEN25_VL_3B_MLX",               # Qwen2.5-VL 3B, Apple Silicon
    "gemma12b": "GEMMA3_12B_MLX",             # Gemma 3 12B, Apple Silicon
    "pixtral12b": "PIXTRAL_12B_MLX",          # Pixtral 12B, Apple Silicon
    "granite_docling": "GRANITEDOCLING_MLX",  # 258M, fast but small
}


def _make_converter(settings=None):
    """Build an in-process Docling converter for the standard or VLM pipeline."""
    from docling.datamodel import vlm_model_specs
    from docling.datamodel.base_models import InputFormat
    from docling.datamodel.pipeline_options import (
        AcceleratorOptions, TableFormerMode, ThreadedPdfPipelineOptions, VlmPipelineOptions,
    )
    from docling.document_converter import DocumentConverter, PdfFormatOption

    settings = settings or {}
    timeout = settings.get("document_timeout")
    accelerator = AcceleratorOptions(device="auto", num_threads=settings.get("threads", DEFAULT_THREADS))
    if settings.get("pipeline", DEFAULT_PIPELINE) == "vlm":
        from docling.pipeline.vlm_pipeline import VlmPipeline

        model = settings.get("vlm_model", DEFAULT_VLM_MODEL)
        spec = getattr(vlm_model_specs, VLM_MODELS.get(model, model), None)
        if spec is None:
            raise ValueError(f"unknown VLM model {model!r}")
        options = VlmPipelineOptions(vlm_options=spec, accelerator_options=accelerator,
                                     document_timeout=timeout)
        format_option = PdfFormatOption(pipeline_cls=VlmPipeline, pipeline_options=options)
    else:
        # Layout model + the PDF's text layer. OCR runs only on bitmap regions (scans, images).
        batch = settings.get("batch_size", DEFAULT_BATCH_SIZE)
        options = ThreadedPdfPipelineOptions(
            do_ocr=True, do_table_structure=True, accelerator_options=accelerator,
            document_timeout=timeout,
            # Bigger batches keep the GPU and CPU busy instead of feeding a few pages at a time.
            layout_batch_size=batch, ocr_batch_size=batch, table_batch_size=batch,
            queue_max_size=max(100, batch * 8),
        )
        options.table_structure_options.mode = TableFormerMode.ACCURATE
        format_option = PdfFormatOption(pipeline_options=options)
    return DocumentConverter(format_options={InputFormat.PDF: format_option})


def converter_label(settings=None):
    settings = settings or {}
    if settings.get("pipeline", DEFAULT_PIPELINE) == "vlm":
        return f"docling-local:vlm:{settings.get('vlm_model', DEFAULT_VLM_MODEL)}"
    return "docling-local:standard"


# Conversion runs in worker processes, one converter each. Threads in a single process
# take turns on Python's GIL, which left the CPU and GPU mostly idle.
_PROCESS_CONVERTER = None


def _init_conversion_process(settings):
    global _PROCESS_CONVERTER
    _PROCESS_CONVERTER = _make_converter(settings)


def _convert_in_process(pdf_path):
    try:
        return convert_pdf(_PROCESS_CONVERTER, Path(pdf_path))
    except Exception as error:  # Docling exceptions don't always pickle; send back plain text.
        raise ValueError(f"{type(error).__name__}: {error}") from None


def make_process_pool(workers, settings):
    return ProcessPoolExecutor(
        max_workers=workers, mp_context=multiprocessing.get_context("spawn"),
        initializer=_init_conversion_process, initargs=(settings,),
    )


def page_markdown(bodies):
    pages = [f"<!-- page: {number} -->\n\n{body.strip()}\n" for number, body in enumerate(bodies, 1)]
    markdown = "\n".join(pages)
    if len(PAGE_MARKER.findall(markdown)) != len(bodies):
        raise ValueError("Unexpected page markers in exported Markdown")
    return markdown, len(bodies)


def convert_pdf(converter, pdf_path):
    result = converter.convert(pdf_path)
    if result.status.value != "success":
        raise ValueError(f"Docling returned {result.status.value}: {result.errors}")
    document = result.document
    page_count = result.input.page_count
    if page_count < 1 or set(document.pages) != set(range(1, page_count + 1)):
        raise ValueError("Docling did not return every PDF page")
    return page_markdown([
        document.export_to_markdown(page_no=number, escape_html=False)
        for number in range(1, page_count + 1)
    ])


def atomic_write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    with temporary.open("wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)


def save_json(path, value):
    atomic_write(path, (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode())


def web_url(base, href):
    href = href.strip()
    if not href or href.startswith("#"):
        return None
    try:
        url = urldefrag(urljoin(base, href))[0]
        parts = urlsplit(url)
        parts.port  # Reject malformed ports along with other invalid URLs.
    except ValueError:
        return None
    if parts.scheme in {"http", "https"} and parts.hostname and parts.username is None:
        return url
    return None


def say(*args, **kwargs):
    """Print progress. A closed console (e.g. a broken `| tee` pipe) must not stop a crawl."""
    try:
        print(*args, **{"flush": True, **kwargs})
    except (BrokenPipeError, OSError, ValueError):
        pass


def clean_seed(url):
    """Repair common seed-list mistakes: two URLs pasted together, stray whitespace."""
    url = (url or "").strip()
    second = re.search(r"(?<=.)https?://", url)
    return web_url("", url[:second.start()] if second else url)


def seed_candidates(seed_url):
    """The seed, then its www / https variants and site root, for when the seed leads off-site."""
    parts = urlsplit(seed_url)
    host = parts.hostname
    hosts = [host] if host.startswith("www.") else [host, f"www.{host}"]
    found = [seed_url]
    for scheme in dict.fromkeys((parts.scheme, "https")):
        for name in hosts:
            for path in dict.fromkeys((parts.path or "/", "/")):
                query = f"?{parts.query}" if parts.query and path != "/" else ""
                found.append(f"{scheme}://{name}{path}{query}")
    return list(dict.fromkeys(found))


def describe_error(error):
    if isinstance(error, httpx.HTTPStatusError):
        code = error.response.status_code
        if code in (401, 403):
            return f"HTTP {code}: site refuses automated requests (blocked); download manually"
        return f"HTTP {code} for {error.request.url}"
    return re.sub(r"\s+", " ", str(error) or type(error).__name__).strip()


def tls_context():
    """Verify certificates with the OS trust store when `truststore` is installed. Unlike
    certifi it can complete chains that are missing an intermediate certificate (seen on
    some council sites), without turning verification off."""
    try:
        import ssl
        import truststore
    except ImportError:
        return True
    return truststore.SSLContext(ssl.PROTOCOL_TLS_CLIENT)


def domain(url):
    return (urlsplit(url).hostname or "").removeprefix("www.")


def pdf_on_seed_domain(url, seed_domain):
    host = domain(url)
    return host == seed_domain or host.endswith(f".{seed_domain}")


def link_priority(url, label):
    """Lower is better. Judge a link by its text and its last path segment, so pages that
    only sit under a matching folder (e.g. /publications-and-updates/public-notices/...) go last."""
    parts = urlsplit(url)
    last = unquote(parts.path).rstrip("/").rsplit("/", 1)[-1]
    direct = f"{label} {last}".replace("_", " ")
    if re.search(ANNUAL, direct, re.I):
        priority = 0
    elif re.search(r"past[\s-]*reports|corporate[\s-]*documents", direct, re.I):
        priority = 1
    elif re.search(r"\bpublications\b|\breports?\b|\bplans?\b", direct, re.I):
        priority = 2
    else:
        priority = 3  # Matched only through a parent folder in the URL.
    return priority + (1 if parts.query else 0)  # Pagination and filter variants last.


# Site menus, mega-menus, breadcrumbs and sidebars repeat across a site, so the links and
# headings inside them say nothing about the section a PDF sits in.
CHROME_TAGS = ("nav", "header", "footer", "aside")
CHROME_CLASS = re.compile(
    r"(?:^|[-_])(?:nav|navbar|navigation|menu|submenu|megamenu|breadcrumbs?|sidebar|footer)(?:[-_]|$)", re.I
)
def in_site_chrome(tag):
    for parent in tag.parents:
        if parent.name in CHROME_TAGS or parent.get("role") in ("navigation", "banner", "contentinfo"):
            return True
        tokens = [*(parent.get("class") or []), parent.get("id") or ""]
        if any(CHROME_CLASS.search(token) for token in tokens if token):
            return True
    return False


def section_is_report(page_is_report, page_has_report_heading, headings):
    """Is a PDF without its own report label in an annual-report context?

    `headings` is the chain of content headings above the link, outermost first. If the page
    has its own annual-report heading, only links under such a heading count, so a "Policies"
    section on a publications page does not inherit it. Otherwise the whole page counts when
    its URL path, <title> or <h1> names a report."""
    if any(REPORT.search(text.replace("_", " ")) for _, text in headings):
        return True
    return page_is_report and not page_has_report_heading


class PageLimitReached(Exception):
    pass


class Fetcher:
    def __init__(self, client, out, force=False, limit=None, conversion_worker=None,
                 queue_size=DEFAULT_QUEUE_SIZE, converter_settings=None, process_workers=0,
                 convert=True):
        self.client = client
        self.out = out
        self.force = force
        self.limit = limit
        self.registry_path = out / "documents.json"
        self.documents = (
            json.loads(self.registry_path.read_text(encoding="utf-8"))
            if self.registry_path.exists()
            else []
        )
        self.cached_urls = {doc["source_url"] for doc in self.documents}
        self.cached_urls.update(
            url for doc in self.documents for url in doc.get("duplicate_urls", [])
        )
        self.conversion_worker = conversion_worker
        self.queue_size = queue_size
        # Saved PDFs that are waiting for, or in, conversion. The semaphore is the
        # back-pressure: crawlers block only when this many PDFs are pending.
        self.pending = {}
        self.slots = BoundedSemaphore(queue_size) if queue_size else None
        self.converter_settings = converter_settings
        self.process_workers = process_workers
        self.process_pool = (make_process_pool(process_workers, converter_settings)
                             if process_workers and convert else None)
        # False: download only, registering PDFs as pending_convert for the `convert` stage.
        self.convert_enabled = convert
        self.stopping = Event()
        self.converter_lock = Lock()
        self.host_lock = Lock()
        self.local = local()
        self.log_lock = Lock()
        self.registry_lock = Lock()
        self.last_request = {}

    def log(self, lga, url, decision, reason, link_text="", found_on_page=None):
        entry = dict(lga=lga, url=url, link_text=link_text, decision=decision, reason=reason)
        if found_on_page:
            entry["found_on_page"] = found_on_page
        with self.log_lock:
            with (self.out / "fetch_log.jsonl").open("a", encoding="utf-8") as stream:
                stream.write(json.dumps(entry, ensure_ascii=False) + "\n")
            if decision != "skipped":
                say(f"{lga} | {decision} | {url} | {reason}")

    @property
    def page_fetches(self):
        return getattr(self.local, "page_fetches", 0)

    @page_fetches.setter
    def page_fetches(self, value):
        self.local.page_fetches = value

    def finish_conversion(self):
        while True:
            with self.registry_lock:
                futures = [future for _, future in self.pending.values()]
            if not futures:
                return
            for future in futures:
                future.result()

    def wait_for_queue_slot(self):
        if self.slots is None:
            return
        if not self.slots.acquire(blocking=False):
            say(f"Docling queue full ({self.queue_size} PDFs). Waiting for a slot.")
            self.slots.acquire()

    def release_slot(self):
        if self.slots is not None:
            self.slots.release()

    def pending_entries(self):
        with self.registry_lock:
            return list(self.pending.values())

    def wait_for_host(self, url):
        host = urlsplit(url).hostname
        # Reserve the next free slot for this host, then sleep outside the lock
        # so crawlers for other hosts keep going.
        with self.host_lock:
            now = time.monotonic()
            slot = max(now, self.last_request.get(host, float("-inf")) + 1)
            self.last_request[host] = slot
        if slot > now:
            time.sleep(slot - now)

    def get(self, url, allowed_domain, *, page=False):
        """GET with manual redirects. `allowed_domain=None` lets redirects go anywhere."""
        for _ in range(11):
            if allowed_domain is None:
                allowed = True
            else:
                allowed = domain(url) == allowed_domain if page else pdf_on_seed_domain(url, allowed_domain)
            if not allowed:
                raise ValueError(f"off-domain redirect to {url}")
            if page:
                if self.page_fetches >= MAX_PAGES:
                    raise PageLimitReached
                self.page_fetches += 1
            response = self.request(url)
            if not response.is_redirect:
                return response.raise_for_status()
            url = web_url(str(response.url), response.headers.get("location", ""))
            if url is None:
                raise ValueError("redirect has no valid HTTP(S) destination")
        raise ValueError("too many redirects")

    def request(self, url):
        """One request, retried on dropped connections, timeouts, 429 and 5xx."""
        for attempt in range(RETRIES + 1):
            self.wait_for_host(url)
            try:
                response = self.client.get(url, follow_redirects=False)
            except httpx.TransportError:
                if attempt == RETRIES:
                    raise
            else:
                if response.status_code not in RETRY_STATUS or attempt == RETRIES:
                    return response
                wait = response.headers.get("retry-after", "")
                if wait.isdigit():
                    time.sleep(min(int(wait), 60))
            time.sleep(RETRY_DELAY * (attempt + 1))

    def open_seed(self, lga, seed_url):
        """Fetch the seed page and decide the council's domain.

        Councils rename domains (parracity -> cityofparramatta) and seed lists hold
        deep links that now redirect to third-party portals. Try the seed, then its
        www/https variants and site root, keeping the first that stays on its own domain.
        If none does, follow a redirect to another .gov.au site as the council's new home."""
        errors, moved = [], None
        for candidate in seed_candidates(seed_url):
            try:
                response = self.get(candidate, None, page=True)
            except (httpx.HTTPError, ValueError) as error:
                errors.append(describe_error(error))
                if isinstance(error, httpx.HTTPStatusError) and error.response.status_code in (401, 403, 429):
                    break  # The host refuses us; other variants of it will too.
                continue
            final = str(response.url)
            if domain(final) == domain(candidate):
                return response, domain(candidate)
            errors.append(f"off-domain redirect to {final}")
            if moved is None and domain(final).endswith(".gov.au"):
                moved = response
        if moved is not None:
            new_domain = domain(str(moved.url))
            self.log(lga, seed_url, "seed_moved", f"site moved to {new_domain}; crawling it instead")
            return moved, new_domain
        raise ValueError("; ".join(dict.fromkeys(errors)))

    def render_seed(self, response):
        from playwright.sync_api import TimeoutError as BrowserTimeout
        from playwright.sync_api import sync_playwright

        seed_url = str(response.url)

        def route_request(route):
            request = route.request
            if request.is_navigation_request() and request.url == seed_url:
                route.fulfill(body=response.content, content_type=response.headers.get(
                    "content-type", "text/html"
                ))
            elif domain(request.url) != domain(seed_url) or request.resource_type not in {
                "script", "xhr", "fetch"
            }:
                route.abort()
            else:
                self.wait_for_host(request.url)
                asset = route.fetch(max_redirects=0, timeout=15_000)
                if 300 <= asset.status < 400:
                    route.abort()
                else:
                    route.fulfill(response=asset)

        with sync_playwright() as playwright:
            browser = playwright.chromium.launch()
            page = browser.new_page(user_agent=USER_AGENT, service_workers="block")
            page.route("**/*", route_request)
            page.goto(seed_url, wait_until="domcontentloaded", timeout=30_000)
            try:
                page.wait_for_selector("a[href]", state="attached", timeout=5_000)
            except BrowserTimeout:
                pass
            return page.content()

    def fetch_council(self, lga, seed_url):
        self.page_fetches = 0
        processed = 0
        if self.conversion_worker is not None:
            say(f"{lga} | crawling | {seed_url}")
        try:
            seed_response, allowed_domain = self.open_seed(lga, seed_url)
        except PageLimitReached:
            return
        except (httpx.HTTPError, ValueError) as error:
            self.log(lga, seed_url, "page_failed", f"seed page failed: {describe_error(error)}")
            return
        # Best-first: the most promising link anywhere on the site is fetched next.
        queue = [(0, 0, 0, seed_url)]
        queued = {seed_url}
        order = count(1)
        visited = set()
        seen_pdfs = set()

        while queue and not self.stopping.is_set():
            _, depth, _, url = heapq.heappop(queue)
            if url in visited:
                continue
            if seed_response is not None:
                response, seed_response = seed_response, None
            else:
                if self.conversion_worker is not None:
                    say(f"{lga} | crawling | {url}")
                try:
                    response = self.get(url, allowed_domain, page=True)
                except PageLimitReached:
                    break
                except (httpx.HTTPError, ValueError) as error:
                    self.log(lga, url, "page_failed", describe_error(error))
                    if self.page_fetches == MAX_PAGES:
                        break
                    continue

            page_url = str(response.url)
            if page_url in visited:
                continue
            visited.update((url, page_url))
            soup = BeautifulSoup(response.text, "html.parser")
            if depth == 0 and not self.has_links(soup, page_url):
                try:
                    soup = BeautifulSoup(self.render_seed(response), "html.parser")
                except Exception as error:
                    self.log(lga, page_url, "browser_failed", str(error))

            base = soup.find("base", href=True)
            base_url = (web_url(page_url, base["href"]) if base else None) or page_url
            page_labels = [unquote(urlsplit(page_url).path)]
            page_labels.extend(
                tag.get_text(" ", strip=True) for tag in soup.find_all(["title", "h1"])
                if tag.name == "title" or not in_site_chrome(tag)
            )
            report_page = any(
                REPORT.search(label.replace("_", " ")) for label in page_labels
            )

            report_heading = any(
                REPORT.search(tag.get_text(" ", strip=True).replace("_", " "))
                for tag in soup.find_all(HEADINGS) if not in_site_chrome(tag)
            )
            heading = ""
            sections = []  # (level, text) of the content headings above the current link.
            for tag in soup.find_all(("a", *HEADINGS)):
                if tag.name in HEADINGS:
                    if in_site_chrome(tag):
                        continue
                    heading = tag.get_text(" ", strip=True)
                    level = int(tag.name[1])
                    sections = [(lvl, text) for lvl, text in sections if lvl < level] + [(level, heading)]
                    continue
                target = web_url(base_url, tag.get("href", ""))
                if target is None:
                    continue
                label = tag.get_text(" ", strip=True)
                path = urlsplit(target).path.rstrip("/")
                filename = unquote(path.rsplit("/", 1)[-1]).split("?", 1)[0]
                if self.is_pdf(tag, target, filename, label):
                    # Menu links need their own report label; other links get report
                    # context only from the section they sit in.
                    report_context = not in_site_chrome(tag) and section_is_report(report_page, report_heading, sections)
                    if self.limit is not None and processed >= self.limit:
                        self.log(
                            lga, target, "skipped", f"council PDF limit reached ({self.limit})",
                            label, page_url,
                        )
                    elif self.consider_pdf(
                        lga, target, label, filename, heading, report_context,
                        page_url, allowed_domain, seen_pdfs,
                    ):
                        processed += 1
                elif depth < MAX_DEPTH and domain(target) == allowed_domain and target not in queued:
                    search_text = f"{unquote(target)} {label}".replace("_", " ")
                    if FOLLOW.search(search_text):
                        queued.add(target)
                        heapq.heappush(queue, (link_priority(target, label), depth + 1, next(order), target))

            if self.limit is not None and processed >= self.limit:
                self.log(lga, page_url, "stopped", f"council PDF limit reached ({self.limit})")
                return
            if self.page_fetches == MAX_PAGES:
                break
        if self.page_fetches == MAX_PAGES:
            self.log(lga, url, "stopped", f"council page cap reached ({MAX_PAGES})")

    @staticmethod
    def has_links(soup, page_url):
        return any(web_url(page_url, tag["href"]) for tag in soup.find_all("a", href=True))

    @staticmethod
    def is_pdf(tag, url, filename, label):
        return (
            filename.lower().endswith(".pdf")
            or tag.get("type", "").lower() == "application/pdf"
            or "doc-pdf" in tag.get("class", [])
            or bool(re.search(r"\bPDF\b(?![\s_-]+(?:viewers?|readers?))", label, re.I))
            # Some council document centres serve files at extensionless URLs.
            or (not Path(filename).suffix and bool(DOCUMENT_ROUTE.search(urlsplit(url).path)))
        )

    def consider_pdf(
        self, lga, url, label, filename, heading, annual_page, page_url, allowed_domain, seen_pdfs
    ):
        def log(decision, reason):
            self.log(lga, url, decision, reason, label, page_url)

        if not pdf_on_seed_domain(url, allowed_domain):
            log("skipped", "PDF is off the seed domain")
            return False
        year, year_source, reason = classify_pdf(label, filename, heading, annual_page)
        if reason:
            log("skipped", reason)
            return False

        if url in seen_pdfs:
            log("skipped", "URL already considered this crawl")
            return False
        if not self.force and url in self.cached_urls:
            log("skipped", "URL already cached")
            return False
        seen_pdfs.add(url)
        self.wait_for_queue_slot()
        queued = False
        try:
            saved, queued = self.save_pdf(lga, url, label, year, year_source, page_url, allowed_domain, log)
            return saved
        finally:
            if not queued:  # A queued PDF's slot is released when its conversion ends.
                self.release_slot()

    def save_pdf(self, lga, url, label, year, year_source, page_url, allowed_domain, log):
        """Download and save one PDF, then convert it. Returns (saved, queued_for_worker)."""

        doc_id = hashlib.sha1(url.encode()).hexdigest()[:10]
        slug = re.sub(r"[^a-z0-9]+", "-", lga.lower()).strip("-") or "council"
        pdf_path = self.out / "pdfs" / slug / f"{doc_id}.pdf"
        md_path = self.out / "markdown" / f"{doc_id}.md"
        try:
            if not self.force and pdf_path.exists():
                data = pdf_path.read_bytes()
            else:
                data = self.get(url, allowed_domain).content
            if b"%PDF-" not in data[:1024]:
                raise ValueError("response has no PDF header")
        except (httpx.HTTPError, ValueError) as error:
            log("download_failed", str(error))
            return False, False

        digest = hashlib.sha256(data).hexdigest()
        if self.force:
            # A refresh may replace a saved file or move an alias between entries.
            for pending, future in self.pending_entries():
                if pending["source_url"] == url or pending["sha256"] == digest:
                    future.result()
        with self.registry_lock:
            duplicate_reason = self.record_duplicate(url, digest)
        if duplicate_reason:
            log("skipped", duplicate_reason)
            return False, False

        previous = pdf_path.read_bytes() if pdf_path.exists() else None
        if previous is not None and previous != data:
            old_digest = hashlib.sha256(previous).hexdigest()
            archive = pdf_path.with_name(f"{doc_id}-{old_digest}.pdf")
            atomic_write(archive, previous)
        if previous != data:
            atomic_write(pdf_path, data)

        entry = {
            "doc_id": doc_id,
            "lga": lga,
            "year": year,
            "year_source": year_source,
            "file": pdf_path.relative_to(self.out).as_posix(),
            "md_path": None,
            "source_url": url,
            "found_on_page": page_url,
            "link_text": label,
            "sha256": digest,
            "n_pages": None,
            "downloaded_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "status": "queued",  # Replaced by ok / rejected_year / convert_failed / pending_convert.
            "converter": converter_label(self.converter_settings),
        }
        self.cached_urls.add(url)
        if not self.convert_enabled:
            entry["status"] = "pending_convert"
            self.record(entry)
            log("saved", "downloaded; conversion deferred (--no-convert)")
            return True, False
        if self.conversion_worker is None:
            self.convert_and_record(entry, pdf_path, md_path)
            return True, False
        say(f"{lga} | queued PDF | {url}")
        with self.registry_lock:
            future = self.conversion_worker.submit(self.convert_queued, entry, pdf_path, md_path)
            self.pending[url] = (entry, future)
        return True, True

    def convert_queued(self, entry, pdf_path, md_path):
        try:
            self.convert_and_record(entry, pdf_path, md_path)
        finally:
            with self.registry_lock:
                self.pending.pop(entry["source_url"], None)
            self.release_slot()

    def record_duplicate(self, url, digest):
        duplicate = next(
            (doc for doc in self.documents if doc["source_url"] != url and doc["sha256"] == digest),
            None,
        )
        if duplicate is not None:
            if any(doc["source_url"] == url for doc in self.documents):
                return f"refreshed PDF SHA-256 matches {duplicate['doc_id']}; kept cached version"
            aliases = duplicate.setdefault("duplicate_urls", [])
            if url not in aliases:
                self.remove_alias(url)
                aliases.append(url)
                save_json(self.registry_path, self.documents)
        else:
            for pending, _ in self.pending.values():
                if pending["source_url"] != url and pending["sha256"] == digest:
                    pending.setdefault("duplicate_urls", []).append(url)
                    duplicate = pending
                    break
        if duplicate is not None:
            self.cached_urls.add(url)
            return f"PDF SHA-256 matches {duplicate['doc_id']}"
        return None

    def remove_alias(self, url):
        for doc in self.documents:
            aliases = doc.get("duplicate_urls", [])
            if url in aliases:
                aliases.remove(url)
                return

    def convert(self, pdf_path):
        if self.process_pool is None:
            converter = getattr(self.local, "converter", None)
            if converter is None:
                with self.converter_lock:
                    converter = self.local.converter = _make_converter(self.converter_settings)
            return convert_pdf(converter, pdf_path)
        pool = self.process_pool
        try:
            return pool.submit(_convert_in_process, str(pdf_path)).result()
        except BrokenProcessPool:
            if self.stopping.is_set():
                raise
            # A worker died (e.g. out of memory). Start fresh workers for the next PDFs.
            with self.converter_lock:
                if self.process_pool is pool:
                    pool.shutdown(wait=False, cancel_futures=True)
                    self.process_pool = make_process_pool(self.process_workers, self.converter_settings)
            raise ValueError("conversion worker process died (out of memory?)") from None

    def close(self):
        if self.process_pool is not None:
            self.process_pool.shutdown(wait=True, cancel_futures=True)

    def stop(self):
        """Ctrl-C: stop crawling, kill conversions, and register unfinished PDFs as pending_convert."""
        self.stopping.set()
        pool = self.process_pool
        if pool is not None:
            for process in list(getattr(pool, "_processes", {}).values()):
                process.terminate()
            pool.shutdown(wait=False, cancel_futures=True)
        with self.registry_lock:
            unfinished = [entry for entry, _ in self.pending.values()]
        unfinished = [entry for entry in unfinished if entry["status"] == "queued"]
        for entry in unfinished:
            entry.update(status="pending_convert", md_path=None, n_pages=None)
            self.record(entry)
        return len(unfinished)

    def record(self, entry):
        """Insert or replace a registry entry and save documents.json atomically."""
        url = entry["source_url"]
        with self.registry_lock:
            self.remove_alias(url)
            for index, prior in enumerate(self.documents):
                if prior["source_url"] == url:
                    if prior["sha256"] == entry["sha256"] and prior.get("duplicate_urls"):
                        aliases = entry.setdefault("duplicate_urls", [])
                        aliases.extend(a for a in prior["duplicate_urls"] if a not in aliases)
                    self.documents[index] = entry
                    break
            else:
                self.documents.append(entry)
            save_json(self.registry_path, self.documents)

    def convert_and_record(self, entry, pdf_path, md_path):
        url = entry["source_url"]
        lga = entry["lga"]

        def log(decision, reason):
            self.log(lga, url, decision, reason, entry["link_text"], entry["found_on_page"])

        say(f"{lga} | converting | {url}")
        try:
            markdown, entry["n_pages"] = self.convert(pdf_path)
        except Exception as error:
            if self.stopping.is_set():
                return  # Interrupted, not failed: stop() registers it as pending_convert.
            entry["status"] = "convert_failed"
            log("convert_failed", f"{type(error).__name__}: {error}")
        else:
            atomic_write(md_path, markdown.encode())
            entry["md_path"] = md_path.relative_to(self.out).as_posix()
            if entry["year_source"] == "content":
                entry["year"] = content_year(markdown)
            if entry["year"] and int(entry["year"][:4]) >= 2010:
                entry["status"] = "ok"
            else:
                entry["status"] = "rejected_year"

        self.record(entry)
        if entry["status"] == "ok":
            log("downloaded", f"converted {entry['n_pages']} pages")
        elif entry["status"] == "rejected_year":
            log("rejected_year", f"first three pages gave year {entry['year'] or 'unknown'}")


def add_converter_options(parser):
    parser.add_argument("--out", type=Path, default=Path("out"))
    parser.add_argument("--workers", type=int, default=DEFAULT_WORKERS,
                        help="PDFs converting at once, each in its own process (default: %(default)s)")
    parser.add_argument("--pipeline", choices=("standard", "vlm"), default=DEFAULT_PIPELINE,
                        help="standard: layout model + PDF text layer, OCR for scans; "
                             "vlm: vision-language model reads each page image (default: %(default)s)")
    parser.add_argument("--vlm-model", default=DEFAULT_VLM_MODEL,
                        help=f"VLM for --pipeline vlm: {', '.join(VLM_MODELS)} or a docling "
                             "vlm_model_specs name (default: %(default)s)")
    parser.add_argument("--threads", type=int, default=DEFAULT_THREADS,
                        help="CPU threads per converter (default: %(default)s)")
    parser.add_argument("--batch-size", type=int, default=DEFAULT_BATCH_SIZE,
                        help="pages per model batch in the standard pipeline (default: %(default)s)")
    parser.add_argument("--document-timeout", type=float,
                        help="give up converting a PDF after this many seconds (default: no limit)")


def converter_settings_from(args):
    return dict(pipeline=args.pipeline, vlm_model=args.vlm_model, threads=args.threads,
                batch_size=args.batch_size, document_timeout=args.document_timeout)


def lock_output(parser, out):
    out.mkdir(parents=True, exist_ok=True)
    lock = (out / ".fetch.lock").open("a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        parser.error(f"another fetch or convert is using {out}")
    return lock


def run_convert(parser, args):
    """Convert saved PDFs registered as pending_convert (and convert_failed with --retry-failed)."""
    settings = converter_settings_from(args)
    statuses = {"pending_convert"} | ({"convert_failed"} if args.retry_failed else set())
    with lock_output(parser, args.out):
        fetcher = Fetcher(None, args.out, converter_settings=settings, process_workers=args.workers)
        todo = [doc for doc in fetcher.documents if doc["status"] in statuses]
        if args.council:
            names = {name.casefold() for name in args.council}
            todo = [doc for doc in todo if doc["lga"].casefold() in names]
        say(f"{len(todo)} documents to convert ({', '.join(sorted(statuses))})")
        done = 0
        with ThreadPoolExecutor(max_workers=args.workers, thread_name_prefix="convert") as pool:
            futures = []
            for doc in todo:
                entry = dict(doc, status="queued", converter=converter_label(settings))
                futures.append(pool.submit(fetcher.convert_and_record, entry, args.out / doc["file"],
                                           args.out / "markdown" / f"{doc['doc_id']}.md"))
            try:
                for future in as_completed(futures):
                    future.result()
                    done += 1
                    if done % 10 == 0 or done == len(futures):
                        say(f"converted {done}/{len(futures)}")
            except KeyboardInterrupt:
                fetcher.stop()
                pool.shutdown(wait=False, cancel_futures=True)
                say(f"Interrupted after {done} documents. The rest stay pending_convert; "
                      "re-run `convert` to continue.")
                raise SystemExit(130)
            finally:
                fetcher.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    stages = parser.add_subparsers(dest="stage", required=True)
    fetch = stages.add_parser("fetch", help="crawl councils, download PDFs, and convert them")
    fetch.add_argument("--seeds", type=Path, default=Path("council_seeds.csv"))
    fetch.add_argument("--council", action="append", help="council name (repeat to include more than one)")
    fetch.add_argument("--limit", type=int, help="maximum PDFs saved per council")
    fetch.add_argument("--force", action="store_true", help="refresh PDFs and retry conversion")
    fetch.add_argument("--no-convert", action="store_true",
                       help="download only; PDFs are registered as pending_convert for the convert stage")
    fetch.add_argument("--sequential", action="store_true",
                       help="one council at a time, converting each PDF before the next download")
    fetch.add_argument("--parallel", action="store_true", help=argparse.SUPPRESS)  # now the default
    fetch.add_argument("--council-workers", type=int, default=DEFAULT_COUNCIL_WORKERS,
                       help="councils crawled at once (default: %(default)s)")
    fetch.add_argument("--queue-size", type=int, default=DEFAULT_QUEUE_SIZE,
                       help="pause crawling when this many saved PDFs await conversion; "
                            "0 = never pause (default: %(default)s)")
    add_converter_options(fetch)
    convert = stages.add_parser("convert", help="convert saved PDFs that are pending_convert")
    convert.add_argument("--retry-failed", action="store_true", help="also retry convert_failed documents")
    convert.add_argument("--council", action="append", help="only this council (repeatable)")
    add_converter_options(convert)
    args = parser.parse_args()
    for option in ("workers", "council_workers", "threads", "batch_size"):
        if getattr(args, option, 1) < 1:
            parser.error(f"--{option.replace('_', '-')} must be at least 1")
    if args.stage == "convert":
        return run_convert(parser, args)
    if args.limit is not None and args.limit < 1:
        parser.error("--limit must be at least 1")
    if args.queue_size < 0:
        parser.error("--queue-size must be 0 (no limit) or more")
    if args.queue_size and args.queue_size < args.workers:
        parser.error("--queue-size must be 0 (no limit) or at least --workers")

    with args.seeds.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        if not {"council_name", "seed_url"}.issubset(reader.fieldnames or []):
            parser.error("the seeds CSV must have council_name and seed_url columns")
        seeds = list(reader)
    if args.council:
        names = {name.casefold() for name in args.council}
        seeds = [row for row in seeds if row["council_name"].casefold() in names]
        missing = names - {row["council_name"].casefold() for row in seeds}
        if missing:
            parser.error("unknown councils: " + ", ".join(sorted(missing)))

    settings = converter_settings_from(args)
    council_workers = 1 if args.sequential else args.council_workers
    convert_inline = args.sequential or args.no_convert
    with (
        lock_output(parser, args.out),
        httpx.Client(headers={"User-Agent": USER_AGENT}, timeout=60, verify=tls_context(),
                     limits=httpx.Limits(max_connections=council_workers * 4)) as client,
    ):
        worker = ThreadPoolExecutor(max_workers=args.workers, thread_name_prefix="convert")
        crawlers = ThreadPoolExecutor(max_workers=council_workers, thread_name_prefix="crawl")
        fetcher = Fetcher(client, args.out, args.force, args.limit,
                          None if convert_inline else worker, args.queue_size, settings,
                          process_workers=0 if args.no_convert else (1 if args.sequential else args.workers),
                          convert=not args.no_convert)

        def crawl(row):
            name = row["council_name"]
            url = clean_seed(row["seed_url"])
            if not name or url is None:
                fetcher.log(name, row["seed_url"], "page_failed", "missing council name or invalid seed URL")
                return
            try:
                fetcher.fetch_council(name, url)
            except Exception as error:  # One broken site must not stop the other councils.
                fetcher.log(name, url, "page_failed", f"crawler error: {type(error).__name__}: {error}")

        try:
            for future in [crawlers.submit(crawl, row) for row in seeds]:
                future.result()
            fetcher.finish_conversion()
        except KeyboardInterrupt:
            pending = fetcher.stop()
            crawlers.shutdown(wait=False, cancel_futures=True)
            worker.shutdown(wait=False, cancel_futures=True)
            say(f"Interrupted. {pending} unconverted PDFs registered as pending_convert. "
                  "Continue with `fetch --no-convert` (crawl only) and/or `convert`.")
            raise SystemExit(130)
        else:
            crawlers.shutdown()
            worker.shutdown()
        finally:
            fetcher.close()

if __name__ == "__main__":
    main()
