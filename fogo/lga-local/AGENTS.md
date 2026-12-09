# AGENTS.md: LGA waste policy miner

Instructions for coding agents working on this repo. Read this before you change anything.

You are allowed to download and use tools such as python, docling, packages, etc.

## Stage 1 spec: fetch

### Input: `council_seeds.csv`

```csv
council_name,seed_url
Inner West Council,https://www.innerwest.nsw.gov.au/about/the-council/annual-reports
City of Sydney,https://www.cityofsydney.nsw.gov.au/...
```

- `seed_url` is the council's website. https and www versions of the links are all allowed variations.
- `council_name` from this file is authoritative. Never guess LGA from filenames in fetch mode.

### Crawl rules

1. Start at the seed URL. Follow page links **on the same domain only**, to a **max depth of 2**. PDF downloads and their redirects may also use subdomains of the seed domain.
2. Only follow a link if its URL or link text matches `annual[\s_-]*report`, `corporate[\s_-]*documents`, `publications`, or `past[\s_-]*reports`.
3. Ignore `robots.txt`. Send a descriptive User-Agent. Wait ≥1 second between requests to the same host.
4. Cap at 200 page fetches per council. Log it and move on if the cap is hit. Use a heuristic search to crawl the site, to head towards reports: best-first over the whole site, ranking links by their text and last URL segment (annual report > past reports / corporate documents > publications > matched only via a parent folder; query-string variants last).
5. Use a headless browser (Playwright) only if a seed page has no links in the plain HTML response, i.e. the page is JS-rendered. Plain `httpx` is the default.

### Which PDFs to download

Download a PDF link only if **all** of these pass:

| Check | Rule |
|---|---|
| **Annual-report page** | The page the link sits on has `annual report` in its `<title>`, `<h1>`, `<h2>`, or URL path. OR the link text / filename itself contains `annual report` (or `annual_report`, `annualreport`, `AR` next to a year). `operational plan`, `delivery program` are also allowed|
| **Not financial** | Link text, filename, and nearest heading do **not** match: `financial statement`, `financial report`, `audited`, `auditor`, `general purpose financial`, `special purpose financial`, `special schedules`, `budget`, `long term financial plan`. Exclude these even if they sit on the annual-report page. **Exception:** a single PDF that combines the annual report with its financial statements is kept when the link text or filename names both with a joining word, e.g. `Annual Report & Financial Statements 2024-25`, `annual-report-2024-25-incl-financial-statements.pdf`, `Annual Report including Audited Financial Statements`. A separate financial volume (`Annual Report 2019-20 – Part 2 Financial Statements`, `Annual Financial Statements 2023-24`) is still excluded. |
| **Year ≥ 2010** | Parse the year from link text, then filename, then nearest heading. Accept `2015`, `2015-16`, `2015/16`, `2015–2016`, `FY16`. For a range, use the **start** year. Keep if ≥ 2010. |
| **Year unknown** | Download anyway. After conversion, regex-search the first 3 pages of the markdown for a year (no LLM). Mark `year_source: "content"`. If the year is < 2010 or still unknown, set `status: "rejected_year"` and keep the file. Never delete it. |
| **Not a duplicate** | Skip if the URL is already in `documents.json`. After download, skip if the SHA-256 of the file matches an existing doc. Councils re-host the same file under different URLs. |

Multi-volume reports (e.g. "Annual Report 2019-20 Part 1") are separate documents. Download every non-financial volume. Part 2 is often the financial statements, and the financial filter excludes it.

### On download: convert immediately

Each PDF goes to docling once its download finishes. Don't batch-convert at the end.

Fetch runs in parallel by default. Several councils are crawled at once (`--council-workers`, default 4; the ≥1 s per-host delay is shared across them). While crawling continues, `--workers` (default 4) PDFs convert at the same time. Crawling never waits for conversion: saved PDFs queue on disk without limit. `--queue-size N` makes the crawlers pause while N PDFs are waiting or converting. `--sequential` restores one council at a time with each PDF converted before the next download.

Conversion runs on a remote **docling-serve** instance (`--docling-url`, env `DOCLING_URL`) using its VLM pipeline (`--vlm-preset`, env `DOCLING_VLM_PRESET`). Use a preset with more than 2B parameters. Each PDF is split locally into `--chunk-pages` page chunks. Up to `--server-concurrency` chunks are sent at once, and each chunk's DoclingDocument JSON is exported page by page, so page numbers stay exact. Pass `--docling-url ''` to fall back to in-process `docling`.

1. Save the PDF to `out/pdfs/<lga-slug>/<doc_id>.pdf`.
2. Convert with the existing `_make_converter()`. Write `out/markdown/<doc_id>.md` with one `<!-- page: N -->` marker per page. **Page markers are required.** Evidence linking depends on them.
3. Write the registry entry to `documents.json` right away (atomic write via `save_json`), so a crash loses at most one document.
4. If conversion fails, keep the PDF, set `status: "convert_failed"`, log the error, and continue.

`doc_id` = first 10 hex chars of SHA-1 of the **source URL**. This keeps IDs stable across re-runs.

### Registry entry (`documents.json`)

```jsonc
{
  "doc_id": "a1b2c3d4e5",
  "lga": "Inner West Council",            // from councils.csv
  "year": "2019-20",
  "year_source": "link_text",            // link_text | filename | heading | content
  "file": "pdfs/inner-west-council/a1b2c3d4e5.pdf",
  "md_path": "markdown/a1b2c3d4e5.md",
  "source_url": "https://.../Annual-Report-2019-20.pdf",
  "found_on_page": "https://.../annual-reports",
  "link_text": "Annual Report 2019-20 (PDF, 12MB)",
  "sha256": "…",
  "n_pages": 214,
  "downloaded_at": "2026-11-26T11:00:00Z",
  "status": "ok"                          // ok | rejected_year | convert_failed
}
```

Later phase (don't implement now): stages 2–4 will process only `status: "ok"` documents and copy `source_url` into each evidence object. Record `source_url` and `found_on_page` accurately now so that link works later.

### Fetch log (`fetch_log.jsonl`)

One line per PDF link considered, **including skipped ones**, with the reason:

```json
{"lga": "...", "url": "...", "link_text": "...", "decision": "skipped", "reason": "financial: 'General Purpose Financial Statements'"}
```

This is how the user audits the filters. Every skip needs a reason a human can read.

## Conventions

- **Single file.** Keep everything in `lga_waste_miner.py` until it passes ~1,500 lines.
- **Every stage is idempotent and cached.** Re-running `fetch` must not re-download or re-convert existing docs. Use `--force` to override.
- **Never delete user data.** Rejected or failed files stay on disk, with a status recorded.
- **No LLM calls in this phase.** All filtering is regex/rules, so it's free and auditable.
- **New dependencies:** add to `requirements.txt`. Expected for fetch: `httpx`, `beautifulsoup4`, `playwright` (optional).

## Testing

Run before you say a change is done:

1. **Unit-test the filters** with a table of real-looking link texts. Must cover:
   - `Annual Report 2015-16` → download
   - `Annual Report 2008/09` → skip (year)
   - `2019-20 Annual Report – Part 2 Financial Statements` → skip (financial)
   - `General Purpose Financial Statements 2021` → skip (financial)
   - `Operational Plan 2022-23` → download
   - `AR_FY18_web.pdf` → download, year 2017
   - `Annual Report (PDF 8MB)` with no year → download, year from content
2. **Crawler test** against a local HTML fixture (`tests/fixtures/*.html`). Don't hit real council sites in tests.
3. **Conversion check**: every `status: "ok"` entry has a markdown file containing at least one `<!-- page: N -->` marker, and `n_pages` matches the marker count.
4. **Smoke test** on 2 real councils with `--limit 3` before any full run.
