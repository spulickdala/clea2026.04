import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from contextlib import redirect_stderr
from unittest.mock import Mock, patch

import waste_convert


SCRATCH = Path.home() / ".hermes/cache/scratch"


def _temporary_directory():
    return tempfile.TemporaryDirectory(dir=SCRATCH if SCRATCH.is_dir() else None)


def _synthetic_pdf(path, pages):
    """Write a minimal PDF with embedded text and no fixture dependencies."""
    kids = " ".join(f"{4 + 2 * i} 0 R" for i in range(len(pages)))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Kids [ {kids} ] /Count {len(pages)} >>".encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    for i, text in enumerate(pages):
        stream_id = 5 + 2 * i
        stream = f"BT /F1 14 Tf 72 720 Td ({text}) Tj ET".encode() if text else b""
        objects.extend([
            ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
             f"/Resources << /Font << /F1 3 0 R >> >> /Contents {stream_id} 0 R >>").encode(),
            f"<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"\nendstream",
        ])
    pdf = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf.extend(f"{i} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(pdf)
    pdf.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        pdf.extend(f"{offset:010d} 00000 n \n".encode())
    pdf.extend(f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    path.write_bytes(pdf)


def _result(path, texts=("FOGO rollout", "", "| Waste stream | Tonnes |"), *, status="success", page_count=None):
    pages = dict(enumerate(texts, 1))
    doc = SimpleNamespace(
        pages=pages,
        export_to_markdown=lambda *, page_no=None: (
            "\n\n".join(texts) if page_no is None else pages[page_no]
        ),
    )
    return SimpleNamespace(
        status=status,
        input=SimpleNamespace(page_count=len(pages) if page_count is None else page_count),
        document=doc,
        errors=[],
    )


class ConvertTests(unittest.TestCase):
    def enter(self, manager):
        result = manager.__enter__()
        self.addCleanup(manager.__exit__, None, None, None)
        return result

    def setUp(self):
        scratch = self.enter(_temporary_directory())
        root = Path(scratch)
        self.reports, self.parsed = root / "reports", root / "parsed"
        self.reports.mkdir()
        self.converter = Mock()
        self.converter.convert.side_effect = _result
        self.factory = self.enter(patch.object(waste_convert, "_make_converter", return_value=self.converter))
        self.stderr = self.enter(redirect_stderr(io.StringIO()))

    def source(self, name, content=b"synthetic PDF bytes"):
        path = self.reports / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def output(self, name="report.pdf"):
        base = self.parsed / "markdown" / name
        return Path(f"{base}.md"), Path(f"{base}.pages.json")

    def run_conversion(self, **kwargs):
        return waste_convert.convert_all(self.reports, self.parsed, **kwargs)

    def test_recursive_order_limit_and_converter_reuse(self):
        later = self.source("z/report.pdf", b"later")
        upper = self.source("a/annual.PDF", b"upper")
        nested = self.source("a/report.pdf", b"nested")
        self.source("ignore.txt")
        (self.reports / "empty.pdf").mkdir()
        self.assertEqual(self.run_conversion(limit=0), dict(converted=0, cached=0, failed=0))
        self.assertEqual(self.run_conversion(limit=2), dict(converted=2, cached=0, failed=0))
        self.factory.assert_called_once_with()
        self.assertEqual([call.args[0] for call in self.converter.convert.call_args_list], [upper, nested])
        for name in ("a/annual.PDF", "a/report.pdf"):
            self.assertTrue(all(path.is_file() for path in self.output(name)))
        self.assertFalse(any(path.exists() for path in self.output("z/report.pdf")))
        self.assertEqual(self.run_conversion(), dict(converted=1, cached=2, failed=0))
        self.assertEqual(self.converter.convert.call_args.args[0], later)

    def test_read_only_inventory_and_stat_only_fast_path(self):
        self.source("report.pdf")
        relative = Path("report.pdf")
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(relative))
        self.assertFalse(self.parsed.exists())
        self.assertEqual(self.run_conversion()["converted"], 1)
        self.assertTrue((self.parsed / "conversion.sqlite3").is_file())
        original_open = Path.open

        def no_document_reads(path, *args, **kwargs):
            if path.is_relative_to(self.reports) or path.is_relative_to(self.parsed / "markdown"):
                raise AssertionError(f"unexpected document read: {path}")
            return original_open(path, *args, **kwargs)

        with (patch.object(Path, "open", no_document_reads),
              patch.object(waste_convert, "_cache_settings", wraps=waste_convert._cache_settings) as settings):
            self.assertEqual(self.run_conversion(), dict(converted=0, cached=1, failed=0))
            with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
                key = inventory.key(relative)
                self.assertIsInstance(key, str)
                self.assertEqual(inventory.key(relative), key)
                self.assertIsNone(inventory.key(Path("../report.pdf")))
                self.assertIsNone(inventory.key(self.reports / relative))
            self.assertEqual(settings.call_count, 2)
        with patch.dict(waste_convert._PDF_OPTIONS, do_ocr=False):
            with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
                self.assertIsNone(inventory.key(relative))
            with patch.object(waste_convert, "_sha256_file", side_effect=AssertionError("rehash")):
                self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=0))
            with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
                changed_key = inventory.key(relative)
                self.assertIsInstance(changed_key, str)
                self.assertNotEqual(changed_key, key)
        self.output()[1].unlink()
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(relative))

    def test_deduplicates_across_paths_and_runs_without_linking_outputs(self):
        self.source("a.pdf")
        self.assertEqual(self.run_conversion()["converted"], 1)
        source = self.source("nested/b.PDF")
        self.assertEqual(self.run_conversion(), dict(converted=0, cached=2, failed=0))
        self.converter.convert.assert_called_once()
        for left, right in zip(self.output("a.pdf"), self.output("nested/b.PDF")):
            self.assertEqual(left.read_bytes(), right.read_bytes())
            self.assertFalse(left.samefile(right))
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            key = inventory.key(Path("a.pdf"))
            self.assertIsInstance(key, str)
            self.assertEqual(key, inventory.key(Path("nested/b.PDF")))
            source.write_bytes(b"changed")
            self.assertIsNone(inventory.key(Path("nested/b.PDF")))
            self.assertEqual(inventory.key(Path("a.pdf")), key)

    def test_rejects_damaged_donor_and_imports_valid_legacy_pair(self):
        self.source("a.pdf")
        self.assertEqual(self.run_conversion()["converted"], 1)
        db = self.parsed / "conversion.sqlite3"
        db.unlink()
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(Path("a.pdf")))
        self.assertFalse(db.exists())
        self.assertEqual(self.run_conversion(), dict(converted=0, cached=1, failed=0))
        markdown, sidecar = self.output("a.pdf")
        sidecar.write_text("{}")
        later = self.source("0.pdf")
        self.assertEqual(self.run_conversion(limit=1), dict(converted=1, cached=0, failed=0))
        self.assertEqual(self.converter.convert.call_args.args[0], later)
        self.assertEqual(sidecar.read_text(), "{}")
        self.assertTrue(markdown.is_file())

    def test_defers_recent_inputs_and_excludes_symlinks(self):
        source = self.source("nested/real.pdf")
        self.source("other.pdf", b"other")
        (self.reports / "link.pdf").symlink_to(source)
        (self.reports / "alias").symlink_to(source.parent, target_is_directory=True)
        now = max(source.stat().st_ctime_ns, (self.reports / "other.pdf").stat().st_ctime_ns)
        with (patch("time.time_ns", return_value=now),
              patch.object(waste_convert, "_sha256_file", side_effect=AssertionError("read recent PDF"))):
            self.assertEqual(self.run_conversion(settle_seconds=30),
                             dict(converted=0, cached=0, failed=0, deferred=2))
        self.factory.assert_not_called()
        with patch("time.time_ns", return_value=now + 31_000_000_000):
            self.assertEqual(self.run_conversion(settle_seconds=30), dict(converted=2, cached=0, failed=0))
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(Path("link.pdf")))
            self.assertIsNone(inventory.key(Path("alias/real.pdf")))
        with self.assertRaises(ValueError):
            self.run_conversion(settle_seconds=-1)

    def test_modification_during_render_preserves_output_and_invalidates_identity(self):
        source = self.source("report.pdf")
        self.assertEqual(self.run_conversion()["converted"], 1)
        original = [path.read_bytes() for path in self.output()]
        source.write_bytes(b"new PDF")

        def modify(path):
            path.write_bytes(b"edited!")
            return _result(path)

        self.converter.convert.side_effect = modify
        self.assertEqual(self.run_conversion(), dict(converted=0, cached=0, failed=1))
        self.assertEqual([path.read_bytes() for path in self.output()], original)
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(Path("report.pdf")))
        self.converter.convert.side_effect = _result
        original_hasher = waste_convert._sha256_file
        with patch.object(waste_convert, "_sha256_file", wraps=original_hasher) as hasher:
            self.assertEqual(self.run_conversion()["converted"], 1)
            hasher.assert_called_once_with(source)

    def test_page_contract_and_content_based_cache(self):
        path = self.source("report.pdf")
        markdown, sidecar = self.output()
        self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=0))
        payload = json.loads(sidecar.read_bytes())
        self.assertEqual(payload, {
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            "pages": [
                {"page": 1, "text": "FOGO rollout"},
                {"page": 2, "text": ""},
                {"page": 3, "text": "| Waste stream | Tonnes |"},
            ],
        })
        self.assertIn("| Waste stream | Tonnes |", markdown.read_text())
        original = path.stat()
        os.utime(path, ns=(original.st_atime_ns, original.st_mtime_ns + 1_000_000_000))
        with patch.object(Path, "read_bytes", side_effect=AssertionError("read unchanged output")):
            self.assertEqual(self.run_conversion(), dict(converted=0, cached=1, failed=0))
        self.factory.assert_called_once_with()
        path.write_bytes(b"different PDF bytes")  # Same size, then restore original timestamps.
        self.assertEqual(path.stat().st_size, original.st_size)
        os.utime(path, ns=(original.st_atime_ns, original.st_mtime_ns))
        self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=0))
        self.assertEqual(json.loads(sidecar.read_bytes())["sha256"], hashlib.sha256(path.read_bytes()).hexdigest())

    def test_cache_invalidation_for_version_options_and_incomplete_pair(self):
        self.source("report.pdf")
        markdown, sidecar = self.output()
        self.assertEqual(self.run_conversion()["converted"], 1)
        with patch.object(waste_convert, "_CACHE_VERSION", "changed"):
            self.assertEqual(self.run_conversion()["converted"], 1)
        with patch.dict(waste_convert._PDF_OPTIONS, do_ocr=False):
            self.assertEqual(self.run_conversion()["converted"], 1)
            self.assertEqual(self.run_conversion()["cached"], 1)
        self.assertEqual(self.run_conversion()["converted"], 1)
        for damaged, contents in ((sidecar, None), (markdown, None), (sidecar, "{}"), (markdown, "truncated")):
            with self.subTest(damaged=damaged, contents=contents):
                if contents is None:
                    damaged.unlink()
                else:
                    damaged.write_text(contents)
                self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=0))
                self.assertEqual(self.run_conversion(), dict(converted=0, cached=1, failed=0))

    def test_partial_results_fail_per_pdf_then_retry(self):
        self.source("a/partial.pdf", b"partial")
        self.source("b/missing-page.pdf", b"missing page")
        self.source("c/crash.pdf", b"crash")
        self.source("z/good.pdf", b"good")
        self.converter.convert.side_effect = [
            _result(None, status="partial_success"), _result(None, page_count=4),
            RuntimeError("synthetic conversion failure"), _result(None),
        ]
        self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=3))
        for name in ("a/partial.pdf", "b/missing-page.pdf", "c/crash.pdf"):
            self.assertIn(name, self.stderr.getvalue())
            self.assertFalse(any(path.exists() for path in self.output(name)))
        self.assertIn("synthetic conversion failure", self.stderr.getvalue())
        self.converter.convert.side_effect = _result
        with patch.object(waste_convert, "_sha256_file", side_effect=AssertionError("rehash")):
            self.assertEqual(self.run_conversion(), dict(converted=3, cached=1, failed=0))

    def test_modification_during_hash_is_not_converted_or_recorded(self):
        source = self.source("report.pdf")
        hasher = waste_convert._sha256_file

        def modify(path):
            sha256 = hasher(path)
            path.write_bytes(b"edited during hash")
            return sha256

        with patch.object(waste_convert, "_sha256_file", side_effect=modify):
            self.assertEqual(self.run_conversion(), dict(converted=0, cached=0, failed=1))
        self.factory.assert_not_called()
        self.assertFalse(any(path.exists() for path in self.output()))
        with waste_convert.ConversionInventory(self.reports, self.parsed) as inventory:
            self.assertIsNone(inventory.key(source.relative_to(self.reports)))
        self.assertEqual(self.run_conversion()["converted"], 1)

    def test_failed_publication_invalidates_old_sidecar_and_removes_temps(self):
        source = self.source("report.pdf")
        self.assertEqual(self.run_conversion()["converted"], 1)
        source.write_bytes(b"new PDF contents")
        markdown, sidecar = self.output()
        replace = os.replace

        def interrupt_commit(src, dst):
            if dst == sidecar:
                self.assertFalse(sidecar.exists())
                raise OSError("simulated interrupted publication")
            return replace(src, dst)

        with patch.object(waste_convert.os, "replace", side_effect=interrupt_commit):
            self.assertEqual(self.run_conversion(), dict(converted=0, cached=0, failed=1))
        self.assertFalse(sidecar.exists())
        self.assertIn("interrupted publication", self.stderr.getvalue())
        self.assertLessEqual(set(markdown.parent.iterdir()), {markdown})
        self.assertEqual(self.run_conversion(), dict(converted=1, cached=0, failed=0))


@unittest.skipUnless(os.environ.get("WASTE_TEST_DOCLING") == "1", "set WASTE_TEST_DOCLING=1 for real Docling")
class RealDoclingTests(unittest.TestCase):
    def test_synthetic_multipage_pdf(self):
        with _temporary_directory() as temporary:
            root = Path(temporary)
            reports, parsed = root / "reports", root / "parsed"
            reports.mkdir()
            first, last = "Council food organics rollout", "Residual waste tonnes by stream"
            _synthetic_pdf(reports / "fixture.pdf", [first, "", last])
            with redirect_stderr(io.StringIO()) as diagnostics:
                result = waste_convert.convert_all(reports, parsed)
            self.assertEqual(result, dict(converted=1, cached=0, failed=0), diagnostics.getvalue())
            base = parsed / "markdown"
            payload = json.loads((base / "fixture.pdf.pages.json").read_bytes())
            self.assertEqual([p["page"] for p in payload["pages"]], [1, 2, 3])
            self.assertIn(first, payload["pages"][0]["text"])
            self.assertNotIn(last, payload["pages"][0]["text"])
            self.assertEqual(payload["pages"][1]["text"].strip(), "")
            self.assertIn(last, payload["pages"][2]["text"])
            self.assertNotIn(first, payload["pages"][2]["text"])
            markdown = (base / "fixture.pdf.md").read_text()
            self.assertIn(first, markdown)
            self.assertIn(last, markdown)
            self.assertEqual(waste_convert.convert_all(reports, parsed), dict(converted=0, cached=1, failed=0))


if __name__ == "__main__":
    unittest.main()
