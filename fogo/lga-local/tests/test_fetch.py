import hashlib
import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from types import SimpleNamespace
from unittest.mock import Mock, patch

import httpx

import lga_waste_miner as miner


FIXTURES = Path(__file__).with_name("fixtures")
SEED = "https://council.test/"
LGA = "Auditable Council"


class FilterTests(unittest.TestCase):
    def test_pdf_filters(self):
        cases = [
            ("Annual Report 2015-16", "", "", False, "2015-16", "link_text", None),
            ("Annual Report 2008/09", "", "", False, "2008-09", "link_text", "year"),
            ("2019-20 Annual Report – Part 2 Financial Statements", "", "", True, None, None, "financial"),
            ("General Purpose Financial Statements 2021", "", "", True, None, None, "financial"),
            ("Operational Plan 2022-23", "", "", False, "2022-23", "link_text", None),
            ("Download", "operational_plan_2022-23.pdf", "", False, "2022-23", "filename", None),
            ("Operational Plan and Budget 2022-23", "", "", False, None, None, "financial"),
            ("Operational Plan – Quarter 4 Report 2022-23", "", "", False, "2022-23", "link_text", None),
            ("Delivery Program 2015–2016", "", "", False, "2015-16", "link_text", None),
            ("Download", "AR_FY18_web.pdf", "", False, "2017", "filename", None),
            ("Download", "AnnualReport2015/16.pdf", "", False, "2015-16", "filename", None),
            ("Annual Report (PDF 8MB)", "", "", False, None, "content", None),
            ("Download", "attachment.pdf", "2015", True, "2015", "heading", None),
            ("Annual Report 2015", "Annual Report 2008.pdf", "2009", False, "2015", "link_text", None),
            ("Download", "attachment.pdf", "Auditor’s report", True, None, None, "financial"),
            ("Download", "attachment.pdf", "2015", False, None, None, "no annual-report context"),
            # One PDF holding the annual report and its financial statements is kept.
            ("Annual Report & Financial Statements 2024-2025", "Bre_AR_2025_web.pdf", "", True,
             "2024-25", "link_text", None),
            ("2024-2025 Annual Report (PDF, 10MB)",
             "annual-report-2024-25-final-incl-financial-statements.pdf", "", True, "2024-25", "link_text", None),
            ("Annual Report 2019/20 including Audited Financial Statements", "", "Financial statements",
             False, "2019-20", "link_text", None),
            ("Annual Report and Financial Statements 2008", "", "", False, "2008", "link_text", "year"),
            # Separate financial volumes are still excluded.
            ("Annual Report 2019-20 - Financial Statements", "", "", True, None, None, "financial"),
            ("Annual Financial Statements 2023-2024", "", "", True, None, None, "financial"),
            ("Download", "annual-financial-statements-2022.pdf", "Annual reports", True, None, None, "financial"),
        ]
        for text, filename, heading, on_report_page, year, source, skip_reason in cases:
            with self.subTest(text=text, filename=filename, heading=heading):
                actual_year, actual_source, reason = miner.classify_pdf(
                    text, filename, heading, on_report_page
                )
                self.assertEqual((actual_year, actual_source), (year, source))
                if skip_reason:
                    self.assertTrue(reason.startswith(skip_reason), reason)
                else:
                    self.assertIsNone(reason)

    def test_content_year_uses_only_first_three_pages(self):
        markdown = (
            "<!-- page: 1 -->\nCouncil\n<!-- page: 2 -->\nContents\n"
            "<!-- page: 3 -->\nAnnual Report 2008/09\n<!-- page: 4 -->\nAnnual Report 2018\n"
        )
        self.assertEqual(miner.content_year(markdown), "2008-09")
        self.assertIsNone(miner.content_year(markdown.replace("Annual Report 2008/09", "")))

    def test_conversion_marks_blank_pages(self):
        document = Mock(pages={1: None, 2: None, 3: None})
        document.export_to_markdown.side_effect = ["Annual Report 2015", "", "Waste policies"]
        converter = Mock()
        converter.convert.return_value = SimpleNamespace(
            status=SimpleNamespace(value="success"),
            input=SimpleNamespace(page_count=3),
            document=document,
        )
        markdown, count = miner.convert_pdf(converter, Path("annual.pdf"))
        self.assertEqual(count, 3)
        self.assertEqual(miner.PAGE_MARKER.findall(markdown), [
            "<!-- page: 1 -->", "<!-- page: 2 -->", "<!-- page: 3 -->",
        ])
        self.assertEqual(miner.content_year(markdown), "2015")


class ConverterTests(unittest.TestCase):
    def test_standard_pipeline_converter(self):
        from docling.datamodel.base_models import InputFormat

        converter = miner._make_converter({"pipeline": "standard", "threads": 2})
        options = converter.format_to_options[InputFormat.PDF].pipeline_options
        self.assertTrue(options.do_ocr and options.do_table_structure)
        self.assertEqual(options.table_structure_options.mode.value, "accurate")
        self.assertEqual(miner.converter_label({"pipeline": "standard"}), "docling-local:standard")

    def test_vlm_pipeline_converter(self):
        from docling.datamodel.base_models import InputFormat
        from docling.pipeline.vlm_pipeline import VlmPipeline

        converter = miner._make_converter({"pipeline": "vlm", "vlm_model": "nanonets"})
        option = converter.format_to_options[InputFormat.PDF]
        self.assertIs(option.pipeline_cls, VlmPipeline)
        self.assertEqual(option.pipeline_options.vlm_options.repo_id, "mlx-community/Nanonets-OCR2-3B-bf16")
        spec = miner._make_converter({"pipeline": "vlm", "vlm_model": "QWEN25_VL_3B_MLX"})
        self.assertIn("Qwen", spec.format_to_options[InputFormat.PDF].pipeline_options.vlm_options.repo_id)
        with self.assertRaisesRegex(ValueError, "unknown VLM model"):
            miner._make_converter({"pipeline": "vlm", "vlm_model": "nope"})


class CrawlerTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.out = Path(directory.name)
        self.events = []
        self.client = httpx.Client(transport=httpx.MockTransport(self.respond))
        self.addCleanup(self.client.close)

    def respond(self, request):
        host, path = request.url.host, request.url.path
        self.events.append(("request", host, path))
        self.assertIn(host, {"council.test", "www.council.test", "eservice.council.test"})
        if path == "/":
            return httpx.Response(200, text=(FIXTURES / "seed.html").read_text())
        if path == "/annual-reports":
            return httpx.Response(302, headers={"location": "https://www.council.test/annual-reports/current"})
        if path == "/annual-reports/current":
            return httpx.Response(200, text=(FIXTURES / "annual_reports.html").read_text())
        if path == "/past-reports":
            return httpx.Response(200, text=(FIXTURES / "past_reports.html").read_text())
        if path == "/publications":
            return httpx.Response(200, text='<a href="/past-reports">Past reports</a>')
        if path == "/publications/plans":
            return httpx.Response(200, text=(FIXTURES / "operational_plans.html").read_text())
        if path == "/corporate-documents":
            return httpx.Response(503)
        if path == "/annual-report-redirect":
            return httpx.Response(302, headers={"location": "https://other.test/annual-reports"})
        if host == "eservice.council.test":
            self.assertEqual((path, request.url.params.get("DocID")), ("/DocumentViewer.aspx", "610926"))
            return httpx.Response(302, headers={"location": "https://www.council.test/hosted-report.pdf"})
        if path == "/redirected-report.pdf":
            return httpx.Response(302, headers={"location": "https://other.test/annual-report.pdf"})
        if path == "/wrong-file.pdf":
            return httpx.Response(200, text="<html>missing PDF</html>")
        if path in {"/part-1.pdf", "/documents/278/part-2", "/same-document.pdf", "/unknown.pdf",
                    "/undated.pdf", "/failed.pdf", "/document.pdf", "/plan.pdf", "/plan-archive.pdf",
                    "/hosted-report.pdf"}:
            content_path = "/part-1.pdf" if path == "/same-document.pdf" else path
            return httpx.Response(200, content=f"%PDF-1.7\n{content_path}".encode())
        self.fail(f"unexpected request: {request.url}")

    def convert(self, _converter, pdf_path):
        source = pdf_path.read_text().splitlines()[1]
        self.events.append(("convert", source))
        if source == "/failed.pdf":
            raise ValueError("broken PDF")
        title = {
            "/unknown.pdf": "Annual Report 2020–2021",
            "/undated.pdf": "No date on the cover",
        }.get(source, "Report cover")
        return f"<!-- page: 1 -->\n{title}\n<!-- page: 2 -->\n\n", 2

    def run_crawl(self, seed=SEED, **kwargs):
        with (
            patch.object(miner.Fetcher, "wait_for_host"),
            patch.object(miner, "_make_converter"),
            patch.object(miner, "convert_pdf", side_effect=self.convert),
        ):
            fetcher = miner.Fetcher(self.client, self.out, **kwargs)
            fetcher.fetch_council(LGA, seed)
            fetcher.finish_conversion()
        # Every queue slot comes back, including after skips and failed downloads.
        if fetcher.slots is not None:
            self.assertEqual(fetcher.slots._value, fetcher.queue_size)
        self.assertEqual(fetcher.pending, {})

    def read_log(self):
        return [
            json.loads(line)
            for line in (self.out / "fetch_log.jsonl").read_text().splitlines()
        ]

    def test_fixture_crawl_and_cache(self):
        self.run_crawl()
        documents = json.loads((self.out / "documents.json").read_text())
        by_name = {item["source_url"].rsplit("/", 1)[-1]: item for item in documents}
        self.assertEqual(set(by_name), {
            "part-1.pdf", "part-2", "unknown.pdf", "undated.pdf", "failed.pdf", "document.pdf",
            "DocumentViewer.aspx?DocID=610926",
        })
        hosted = by_name["DocumentViewer.aspx?DocID=610926"]
        self.assertEqual((hosted["year"], hosted["status"]), ("2011-12", "ok"))
        self.assertEqual(by_name["unknown.pdf"]["year"], "2020-21")
        self.assertEqual(by_name["unknown.pdf"]["year_source"], "content")
        self.assertEqual(by_name["undated.pdf"]["status"], "rejected_year")
        self.assertEqual(by_name["failed.pdf"]["status"], "convert_failed")
        self.assertEqual(by_name["document.pdf"]["year_source"], "heading")
        for doc in documents:
            self.assertEqual(doc["lga"], LGA)
            self.assertEqual(doc["found_on_page"], "https://www.council.test/annual-reports/current")
            self.assertEqual(doc["doc_id"], hashlib.sha1(doc["source_url"].encode()).hexdigest()[:10])
            self.assertTrue((self.out / doc["file"]).is_file())
            if doc["status"] == "ok":
                markdown = (self.out / doc["md_path"]).read_text()
                self.assertGreater(doc["n_pages"], 0)
                markers = [f"<!-- page: {page} -->" for page in range(1, doc["n_pages"] + 1)]
                self.assertEqual(miner.PAGE_MARKER.findall(markdown), markers)

        log = self.read_log()
        skips = [row["reason"] for row in log if row["decision"] == "skipped"]
        for expected in ("financial", "SHA-256", "already considered", "year 2009",
                         "off the seed domain", "no annual-report context"):
            self.assertTrue(any(expected in reason for reason in skips), skips)
        self.assertTrue(any(row["decision"] == "download_failed" for row in log))
        self.assertTrue(any(row["decision"] == "download_failed" and "off-domain redirect" in row["reason"]
                            for row in log))
        self.assertEqual(self.events[1][2], "/annual-reports")
        part_1_index = self.events.index(("request", "www.council.test", "/part-1.pdf"))
        self.assertEqual(self.events[part_1_index + 1], ("convert", "/part-1.pdf"))

        self.events.clear()
        self.run_crawl()
        self.assertFalse(any(event[0] == "convert" for event in self.events))
        self.assertEqual(
            [event[-1] for event in self.events if event[-1].endswith(".pdf")],
            ["/wrong-file.pdf", "/redirected-report.pdf"],
        )

    def test_page_cap_includes_redirect_requests(self):
        with patch.object(miner, "MAX_PAGES", 2):
            self.run_crawl()
        self.assertEqual(len(self.events), 2)
        self.assertIn("page cap reached", self.read_log()[-1]["reason"])

    def test_crawl_downloads_dated_operational_plans(self):
        self.run_crawl(seed=f"{SEED}publications/plans")
        documents = json.loads((self.out / "documents.json").read_text())
        self.assertEqual(
            [(doc["year"], doc["year_source"], doc["status"]) for doc in documents],
            [("2022-23", "heading", "ok"), ("2021-22", "link_text", "ok")],
        )
        for doc in documents:
            self.assertTrue((self.out / doc["file"]).is_file())
            markdown = (self.out / doc["md_path"]).read_text()
            self.assertEqual(len(miner.PAGE_MARKER.findall(markdown)), doc["n_pages"])

    def test_browser_fallback_is_only_for_linkless_seed(self):
        requests = []

        def respond(request):
            requests.append(request.url.path)
            return httpx.Response(200, text="<script>render()</script>")

        with (
            httpx.Client(transport=httpx.MockTransport(respond)) as client,
            patch.object(miner.Fetcher, "wait_for_host"),
            patch.object(
                miner.Fetcher, "render_seed",
                return_value='<a href="/annual-reports">Annual reports</a>',
            ) as render,
        ):
            miner.Fetcher(client, self.out).fetch_council(LGA, SEED)

        self.assertEqual(requests, ["/", "/annual-reports"])
        render.assert_called_once()

    def test_pdf_limit_and_force(self):
        self.run_crawl(limit=1)
        self.assertEqual([event for event in self.events if event[0] == "convert"], [("convert", "/part-1.pdf")])
        self.assertTrue(any("PDF limit reached" in row["reason"] for row in self.read_log()))
        self.events.clear()
        self.run_crawl(limit=1, force=True)
        self.assertIn(("request", "www.council.test", "/part-1.pdf"), self.events)
        self.assertIn(("convert", "/part-1.pdf"), self.events)
        self.assertEqual(len(json.loads((self.out / "documents.json").read_text())), 1)

    def test_parallel_downloads_during_conversion(self):
        converting_first = Event()
        queued_reports = Event()
        get = self.client.get
        convert = self.convert
        finish = miner.Fetcher.finish_conversion

        def get_pdf(url, **kwargs):
            response = get(url, **kwargs)
            if url.endswith("/documents/278/part-2"):
                self.assertTrue(converting_first.wait(5))
            return response

        def convert_pdf(converter, pdf_path):
            if pdf_path.read_bytes().endswith(b"/part-1.pdf"):
                converting_first.set()
                self.assertTrue(queued_reports.wait(5))
            return convert(converter, pdf_path)

        def finish_after_check(fetcher):
            try:
                self.assertEqual(len(list((self.out / "pdfs").rglob("*.pdf"))), 3)
                self.assertFalse((self.out / "documents.json").exists())
            finally:
                queued_reports.set()
            finish(fetcher)

        with (
            ThreadPoolExecutor(max_workers=1) as worker,
            patch.object(self.client, "get", side_effect=get_pdf),
            patch.object(self, "convert", side_effect=convert_pdf),
            patch.object(miner.Fetcher, "finish_conversion", finish_after_check),
        ):
            self.run_crawl(limit=3, conversion_worker=worker, queue_size=3)

        documents = json.loads((self.out / "documents.json").read_text())
        self.assertEqual([doc["status"] for doc in documents], ["ok", "ok", "ok"])
        self.assertEqual([doc["n_pages"] for doc in documents], [2, 2, 2])
        self.assertEqual(documents[0]["duplicate_urls"], ["https://www.council.test/same-document.pdf"])


if __name__ == "__main__":
    unittest.main()
