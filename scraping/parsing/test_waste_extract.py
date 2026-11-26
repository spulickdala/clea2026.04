import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from waste_extract import extract_report


class ExtractReportTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cache = Path(tmp.name) / "cache"
        self.document = {"doc_id": "report-1", "file": "synthetic.pdf"}
        self.pages = [{"page": 7, "text": "Council offers a standard FOGO service."}]
        self.organics = {
            "kind": "organics",
            "page": 7,
            "quote": "standard FOGO service",
            "description": "Council operates FOGO.",
            "event_type": "fogo_operational",
            "date": None,
            "date_precision": "unknown",
        }
        self.prompts = []

    def extract(self, *, pages=None, model="fake-v1", raw=None):
        def backend(prompt):
            self.prompts.append(prompt)
            return raw if raw is not None else json.dumps({"observations": [self.organics]})

        return extract_report(
            self.document, self.pages if pages is None else pages,
            backend, self.cache, model_key=model,
        )

    def test_no_hits_does_not_call_backend(self):
        pages = [{"page": 1, "text": "Council elections and road resurfacing."}]
        self.assertEqual(self.extract(pages=pages), {"observations": [], "matched_pages": 0})
        self.assertEqual(self.prompts, [])
        self.assertEqual(self.extract(pages=[]), {"observations": [], "matched_pages": 0})

    def test_bounded_retrieval_keeps_late_table_header_and_matching_row(self):
        filler = "\n".join(f"| item {i} | 0 |" for i in range(3000))
        pages = [
            {"page": 2, "text": "Road resurfacing\n" * 5000},
            {"page": 3, "text": "Recycling collection changed.\n\n" * 5000},
            {"page": 11, "text": (
                "### Materials collected\n\n| Material | 2023–24 (t) |\n| --- | ---: |\n"
                + filler + "\n| Residual waste | 83 |\n"
            )},
        ]
        waste = {
            "kind": "waste", "page": 11, "quote": "| Residual waste | 83 |",
            "description": "Reported residual waste", "value": "83", "unit": "t",
            "period": "2023–24",
        }
        expected = {"observations": [waste]}
        self.assertEqual(self.extract(pages=pages, raw=json.dumps(expected)), expected)
        prompt, = self.prompts
        self.assertLess(len(prompt), 30_000)
        self.assertNotIn("Road resurfacing", prompt)
        evidence = json.loads(prompt.split("\nPage excerpts: ", 1)[1])
        table = "\n".join(part for item in evidence if item["page"] == 11 for part in item["excerpts"])
        self.assertIn("### Materials collected", table)
        self.assertIn("| Material | 2023–24 (t) |", table)
        self.assertIn("| --- | ---: |", table)
        self.assertIn(waste["quote"], table)
        self.assertNotIn("| item 1000 |", table)

    def test_waste_caption_retrieves_numeric_rows_without_row_keywords(self):
        pages = [{"page": 4, "text": (
            "Waste collected by service\n\n| Service | Tonnes |\n| --- | --- |\n"
            "| Kerbside | 400 |\n| Drop-off | 35 |"
        )}]
        self.extract(pages=pages, raw='{"observations":[]}')
        self.assertIn("| Drop-off | 35 |", self.prompts[0])

    def test_matching_table_row_gets_priority_over_context_only_rows(self):
        filler = "\n".join(f"| Item {i}: {'x' * 600} | 0 |" for i in range(12))
        pages = [{"page": 7, "text": (
            "Waste collected\n\n| Service | Tonnes |\n| --- | --- |\n"
            + filler + f"\n| Standard FOGO service {'x' * 600} | 85 |"
        )}]
        self.organics["quote"] = "Standard FOGO service"
        self.assertEqual(self.extract(pages=pages), {"observations": [self.organics]})

    def test_table_evidence_does_not_allow_quote_across_omitted_rows(self):
        pages = [{"page": 7, "text": (
            "| Service | 2025 (t) |\n| --- | --- |\n"
            "| Kerbside | 10 |\n| Standard FOGO service | 85 |"
        )}]
        self.organics["quote"] = "| --- | --- |\n| Standard FOGO service | 85 |"
        with self.assertRaisesRegex(ValueError, "quote is not present"):
            self.extract(pages=pages)

    def test_clipped_table_header_does_not_create_a_quote(self):
        pages = [{"page": 7, "text": (
            f"| Service | {'x' * 500} |\n| --- | --- |\n| Standard FOGO service | 85 |"
        )}]
        self.organics["quote"] = "xxxxx\n| --- | --- |"
        with self.assertRaisesRegex(ValueError, "quote is not present"):
            self.extract(pages=pages)

    def test_long_single_line_still_retrieves_hit(self):
        pages = [{"page": 7, "text": ("Unrelated material. " * 3000) + self.pages[0]["text"]}]
        self.assertEqual(self.extract(pages=pages), {"observations": [self.organics]})
        self.assertLess(len(self.prompts[0]), 30_000)

    def test_caches_by_prompt_and_model_including_empty_observations(self):
        self.assertEqual(self.extract(), {"observations": [self.organics]})
        self.assertEqual(self.extract(raw="invalid"), {"observations": [self.organics]})
        self.assertEqual(len(self.prompts), 1)
        self.extract(model="fake-v2")
        changed = [{"page": 7, "text": self.pages[0]["text"] + " It runs weekly."}]
        self.extract(pages=changed)
        self.assertEqual(len(self.prompts), 3)
        self.assertEqual(self.extract(model="empty", raw='{"observations":[]}'), {"observations": []})
        self.assertEqual(self.extract(model="empty", raw="invalid"), {"observations": []})
        self.assertEqual(len(self.prompts), 4)

    def test_malformed_responses_raise_and_do_not_populate_cache(self):
        bad_responses = [
            "```json\n{}\n```", "[]", "{}", '{"observations":null}',
            '{"observations":[],"observations":[]}', '{"observations":[1]}',
        ]
        for change in (
            {"kind": "other"}, {"page": True}, {"page": 8}, {"quote": ""},
            {"quote": "standard FOGO collections"}, {"description": 1},
            {"event_type": "fogo_launch"}, {"date": "2025-02-29"},
            {"date": "2023-13"}, {"date": "2023-1"}, {"date_precision": "week"},
            {"service_scope": []}, {"unit": "t"},
        ):
            bad_responses.append(json.dumps({"observations": [self.organics | change]}))
        bad_responses.append(json.dumps({"observations": [{
            k: v for k, v in self.organics.items() if k != "date"
        }]}))
        bad_responses.append(json.dumps({"observations": [{
            "kind": "waste", "page": 7, "quote": "standard FOGO service",
            "description": "waste", "value": 83,
        }]}))
        for raw in bad_responses:
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                self.extract(raw=raw)
        self.assertFalse(list(self.cache.glob("*.json")))
        self.assertEqual(self.extract(), {"observations": [self.organics]})

    def test_does_not_accept_quote_outside_retrieved_excerpts(self):
        pages = [{"page": 7, "text": (
            "Unseen opening claim.\n" + "Unrelated paragraph.\n" * 100 + self.pages[0]["text"]
        )}]
        self.organics["quote"] = "Unseen opening claim."
        with self.assertRaises(ValueError):
            self.extract(pages=pages)

    def test_accepts_source_quote_across_line_wrap_and_valid_iso_dates(self):
        pages = [{"page": 7, "text": "Council offers a standard FOGO\nservice."}]
        for date, precision in (("2024", "year"), ("2024-02", "month"), ("2024-02-29", "day")):
            with self.subTest(date=date):
                self.organics.update(date=date, date_precision=precision)
                self.assertEqual(self.extract(pages=pages, model=date), {"observations": [self.organics]})

    def test_corrupt_cache_is_replaced_only_by_validated_response(self):
        self.extract()
        path, = self.cache.glob("*.json")
        path.write_text('{"observations":[1]}', encoding="utf-8")
        with self.assertRaises(ValueError):
            self.extract(raw="not JSON")
        self.assertEqual(path.read_text(encoding="utf-8"), '{"observations":[1]}')
        expected = {"observations": [self.organics]}
        self.assertEqual(self.extract(), expected)
        self.assertEqual(json.loads(path.read_text(encoding="utf-8")), expected)
        self.assertEqual(list(self.cache.iterdir()), [path])


if __name__ == "__main__":
    unittest.main()
