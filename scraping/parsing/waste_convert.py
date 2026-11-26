"""Convert local waste-report PDFs to Markdown and physical-page sidecars."""

from __future__ import annotations

from collections.abc import Callable, Iterable
from contextlib import ExitStack, closing
import hashlib
from importlib import metadata
import json
import math
import os
from pathlib import Path
import sqlite3
import stat
import sys
from tempfile import NamedTemporaryFile
import time


# Bump when conversion or export behavior changes outside the options below.
_CACHE_VERSION = 1
_PDF_OPTIONS = {"do_ocr": True, "do_table_structure": True, "enable_remote_services": False}
_INVENTORY_NAME = "conversion.sqlite3"
_SCHEMA = """
CREATE TABLE IF NOT EXISTS source_hashes (
    path TEXT PRIMARY KEY, source TEXT NOT NULL, sha TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS conversions (
    path TEXT PRIMARY KEY, source TEXT NOT NULL, identity TEXT NOT NULL,
    settings BLOB NOT NULL, markdown TEXT NOT NULL, sidecar TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS conversions_identity ON conversions (identity, path);
CREATE TABLE IF NOT EXISTS attempts (
    path TEXT PRIMARY KEY, source TEXT NOT NULL, settings BLOB NOT NULL, outcome TEXT NOT NULL
);
"""


def _make_converter():
    # Import lazily: checking already converted reports does not load Docling.
    from docling.datamodel.base_models import InputFormat
    from docling.datamodel.pipeline_options import PdfPipelineOptions
    from docling.document_converter import DocumentConverter, PdfFormatOption

    return DocumentConverter(
        allowed_formats=[InputFormat.PDF],
        format_options={InputFormat.PDF: PdfFormatOption(
            pipeline_options=PdfPipelineOptions(**_PDF_OPTIONS),
        )},
    )


def _cache_settings() -> bytes:
    versions = {}
    for package in ("docling", "docling-slim", "docling-core", "docling-parse", "docling-ibm-models"):
        try:
            versions[package] = metadata.version(package)
        except metadata.PackageNotFoundError:
            versions[package] = None
    return json.dumps({
        "schema": _CACHE_VERSION,
        "versions": versions,
        "options": _PDF_OPTIONS,
        "artifacts_path": os.environ.get("DOCLING_ARTIFACTS_PATH"),
    }, sort_keys=True).encode("utf-8")


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _cache_header(key: bytes, markdown: bytes, sidecar: bytes) -> bytes:
    digest = hashlib.sha256(key + hashlib.sha256(markdown).digest() + hashlib.sha256(sidecar).digest())
    # Keep the public sidecar schema unchanged; Markdown hides the cache metadata.
    return f"<!-- waste-convert:{digest.hexdigest()} -->".encode("ascii")


def _read_cached(markdown: Path, sidecar: Path, key: bytes) -> tuple[bytes, bytes] | None:
    try:
        pages = sidecar.read_bytes()
        md = markdown.read_bytes()
    except OSError:
        return None
    header, newline, body = md.partition(b"\n")
    return (md, pages) if newline and header == _cache_header(key, body, pages) else None


def _output_paths(parsed: Path, relative: Path) -> tuple[Path, Path]:
    base = parsed / "markdown" / relative
    return base.with_name(base.name + ".md"), base.with_name(base.name + ".pages.json")


def _file_stat(path: Path) -> os.stat_result | None:
    try:
        info = path.lstat()
    except (FileNotFoundError, NotADirectoryError):
        return None
    return info if stat.S_ISREG(info.st_mode) else None


def _source_stat(reports: Path, relative: Path) -> os.stat_result | None:
    if relative.anchor or ".." in relative.parts or relative.suffix.lower() != ".pdf":
        return None
    directory = reports
    try:
        for part in relative.parts[:-1]:
            directory /= part
            if not stat.S_ISDIR(directory.lstat().st_mode):
                return None
    except (FileNotFoundError, NotADirectoryError):
        return None
    return _file_stat(reports / relative)


def _signature(info: os.stat_result | None) -> str | None:
    if info is None:
        return None
    return f"{info.st_dev}:{info.st_ino}:{info.st_mtime_ns}:{info.st_ctime_ns}:{info.st_size}"


def _output_signatures(paths: tuple[Path, Path]) -> tuple[str | None, str | None]:
    markdown, sidecar = paths
    return _signature(_file_stat(markdown)), _signature(_file_stat(sidecar))


def _current_key(db, relative, source, settings, paths) -> str | None:
    row = db.execute(
        "SELECT identity, markdown, sidecar FROM conversions WHERE path=? AND source=? AND settings=?",
        (relative.as_posix(), source, settings),
    ).fetchone()
    if row and _output_signatures(paths) == row[1:]:
        return row[0]
    return None


class ConversionInventory:
    """Read-only context manager for looking up current conversions by PDF path."""

    def __init__(self, reports: Path, parsed: Path):
        self._reports = reports
        self._parsed = parsed
        self._db = None

    def __enter__(self) -> ConversionInventory:
        database = self._parsed / _INVENTORY_NAME
        if database.is_file():
            self._settings = _cache_settings()
            self._db = sqlite3.connect(database.absolute().as_uri() + "?mode=ro", uri=True)
        return self

    def __exit__(self, *exc) -> None:
        if self._db is not None:
            self._db.close()
            self._db = None

    def key(self, relative: Path) -> str | None:
        """Return an opaque content/settings key only for a stat-current pair."""
        if self._db is None:
            return None
        try:
            source = _signature(_source_stat(self._reports, relative))
            if source is not None:
                key = _current_key(self._db, relative, source, self._settings, _output_paths(self._parsed, relative))
                if key and _signature(_source_stat(self._reports, relative)) == source:
                    return key
        except OSError:
            return None
        return None

    def latest_problem(self, relative: Path) -> str | None:
        """Return failed/deferred for the current source and settings only."""
        if self._db is None:
            return None
        try:
            source = _signature(_source_stat(self._reports, relative))
            row = self._db.execute("SELECT outcome FROM attempts WHERE path=? AND source=? AND settings=?",
                                   (relative.as_posix(), source, self._settings)).fetchone()
        except (OSError, sqlite3.OperationalError) as error:
            if isinstance(error, sqlite3.OperationalError) and str(error) != 'no such table: attempts':
                raise
            return None
        return row[0] if row else None


def _reuse_pair(parsed, db, relative, paths, key):
    """Return (bytes to publish or None, existing signatures or None)."""
    signatures = _output_signatures(paths)
    own = db.execute("SELECT identity, markdown, sidecar FROM conversions WHERE path=?",
                     (relative.as_posix(),)).fetchone()
    if own and own[1:] == signatures:
        if own[0] == key.hex():
            return None, signatures  # Source stat changed, but content did not.
    elif None not in signatures and _read_cached(*paths, key) and _output_signatures(paths) == signatures:
        return None, signatures  # Import a legacy pair, or revalidate same-content artifacts.

    for path, md_sig, page_sig in db.execute(
        "SELECT path, markdown, sidecar FROM conversions WHERE identity=? AND path<>? ORDER BY path",
        (key.hex(), relative.as_posix()),
    ):
        donor = _output_paths(parsed, Path(path))
        expected = (md_sig, page_sig)
        try:
            if _output_signatures(donor) != expected:
                continue
            data = _read_cached(*donor, key)
            if data and _output_signatures(donor) == expected:
                return data, None
        except OSError:
            continue
    return None, None


def _render(converter, pdf: Path, sha256: str) -> tuple[bytes, bytes]:
    result = converter.convert(pdf)
    if result.status != "success":
        detail = "; ".join(error.error_message for error in result.errors)
        raise ValueError(f"Docling status {result.status}: {detail or 'no error details'}")

    count = result.input.page_count
    page_numbers = range(1, count + 1)
    document = result.document
    if count < 1 or set(document.pages) != set(page_numbers):
        raise ValueError(f"Docling did not return all {count} physical PDF pages")

    pages = [{"page": number, "text": document.export_to_markdown(page_no=number)}
             for number in page_numbers]
    markdown = document.export_to_markdown().encode("utf-8")
    sidecar = json.dumps({"sha256": sha256, "pages": pages}, ensure_ascii=False).encode("utf-8") + b"\n"
    return markdown, sidecar


def _publish(markdown: Path, sidecar: Path, md_data: bytes, pages_data: bytes,
             check_source: Callable[[], None]) -> None:
    markdown.parent.mkdir(parents=True, exist_ok=True)
    with ExitStack() as cleanup:
        staged = []
        for output, data in ((markdown, md_data), (sidecar, pages_data)):
            with NamedTemporaryFile(dir=output.parent, prefix=".waste-convert-", delete=False) as handle:
                temporary = Path(handle.name)
                cleanup.callback(temporary.unlink, missing_ok=True)
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
            staged.append((temporary, output))

        # Preserve the previous pair through rendering and staging. Once replacement
        # starts, an incomplete publication must not leave the old page marker.
        check_source()
        sidecar.unlink(missing_ok=True)
        for temporary, output in staged:
            os.replace(temporary, output)


def _convert_one(db: sqlite3.Connection, reports: Path, parsed: Path, relative: Path,
                 settings: bytes, settle_ns: float,
                 render: Callable[[Path, str], tuple[bytes, bytes]]) -> str:
    pdf = reports / relative
    name = relative.as_posix()
    paths = _output_paths(parsed, relative)
    info = _source_stat(reports, relative)
    if info is None:
        raise ValueError("PDF disappeared or stopped being a regular file")
    source = _signature(info)

    def check_source() -> None:
        if _signature(_source_stat(reports, relative)) != source:
            raise ValueError("PDF changed during conversion")

    if _current_key(db, relative, source, settings, paths):
        check_source()
        return "cached"
    if settle_ns and time.time_ns() - max(info.st_mtime_ns, info.st_ctime_ns) < settle_ns:
        return "deferred"

    row = db.execute("SELECT sha FROM source_hashes WHERE path=? AND source=?", (name, source)).fetchone()
    if row:
        sha256 = row[0]
    else:
        sha256 = _sha256_file(pdf)
        check_source()
        db.execute("INSERT OR REPLACE INTO source_hashes VALUES (?, ?, ?)", (name, source, sha256))

    key = hashlib.sha256(sha256.encode("ascii") + settings).digest()
    data, signatures = _reuse_pair(parsed, db, relative, paths, key)
    outcome = "cached"
    if signatures is None:
        check_source()
        if data is None:
            md, pages = render(pdf, sha256)
            data = (_cache_header(key, md, pages) + b"\n" + md, pages)
            outcome = "converted"
        _publish(*paths, *data, check_source)
        signatures = _output_signatures(paths)
        if None in signatures:
            raise ValueError("conversion output disappeared during publication")
    check_source()
    db.execute("INSERT OR REPLACE INTO conversions VALUES (?, ?, ?, ?, ?, ?)",
               (name, source, key.hex(), settings, *signatures))
    return outcome


def convert_all(
    reports: Path, parsed: Path, *, limit: int | None = None, settle_seconds: float = 0,
    relatives: Iterable[Path] | None = None,
) -> dict:
    """Convert PDFs in relative-path order; reused pairs count as cached.

    Report recent inputs needing work as deferred, omitting that count at zero.
    Use ConversionInventory to distinguish current pairs from preserved old outputs.
    """
    if limit is not None and limit < 0:
        raise ValueError("limit must be nonnegative")
    if not math.isfinite(settle_seconds) or settle_seconds < 0:
        raise ValueError("settle_seconds must be finite and nonnegative")
    counts = {"converted": 0, "cached": 0, "failed": 0}
    if limit == 0:
        return counts
    if relatives is None:
        candidates = (p.relative_to(reports) for p in reports.rglob("*")
                      if p.suffix.lower() == ".pdf" and _file_stat(p))
    else:
        candidates = (relative for relative in relatives if _source_stat(reports, relative))
    inventory = sorted(set(candidates), key=lambda path: path.as_posix())
    if not inventory:
        return counts

    settings = _cache_settings()
    settle_ns = settle_seconds * 1e9
    converter = None

    def render(pdf: Path, sha256: str) -> tuple[bytes, bytes]:
        nonlocal converter
        if converter is None:
            converter = _make_converter()
        return _render(converter, pdf, sha256)

    parsed.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(parsed / _INVENTORY_NAME, timeout=30)) as db:
        db.executescript("BEGIN IMMEDIATE;\n" + _SCHEMA + "COMMIT;")
        for relative in inventory[:limit]:
            # Serialize conversion writers so a recorded pair cannot mix publications.
            with db:
                db.execute("BEGIN IMMEDIATE")
                initial_source = _signature(_source_stat(reports, relative))
                try:
                    outcome = _convert_one(db, reports, parsed, relative, settings, settle_ns, render)
                except sqlite3.Error:
                    raise
                except Exception as exc:
                    # Keep a verified source hash, but never record a failed pair.
                    outcome = "failed"
                    print(f"{relative.as_posix()}: {type(exc).__name__}: {exc}", file=sys.stderr)
                if outcome in {"failed", "deferred"} and initial_source is not None:
                    db.execute("INSERT OR REPLACE INTO attempts VALUES (?, ?, ?, ?)",
                               (relative.as_posix(), initial_source, settings, outcome))
                else:
                    db.execute("DELETE FROM attempts WHERE path=?", (relative.as_posix(),))
            counts[outcome] = counts.get(outcome, 0) + 1
    return counts
