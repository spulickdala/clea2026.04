# Australian council annual and financial report crawlers

Two independently runnable implementations, R-first and Python, with a shared seed registry and CSV output schemas. Built with two GPT-6 Sol workers at medium reasoning, then independently reviewed and tested.

**Status: locally tested implementation, not a completed national collection.** No council sites have been crawled and no live seed validation has run. HTTP tests use synthetic local sites and PDFs. The national historical council universe still requires reconciliation.

## Delivered files

| File | Purpose |
|---|---|
| `crawl_council_reports.R` | R entry point |
| `crawl_council_reports.py` | Python entry point |
| `crawler_config.json` | Shared settings; live requests require replacing the contact placeholder |
| `data/lgas/council_seeds.csv` | Consolidated source-derived registry, compiled before any council crawling |
| `data/lgas/seed_extraction_audit.csv` | Per-entry extraction provenance, including unresolved directory URLs |
| `reports/wa_pdf_source_audit.json` | Independent WA PDF extraction audit and source hash |
| `reports/baseline_coverage/coverage.csv` | Uncrawled 2010–2026 coverage baseline |
| `reports/verification.json` | Actual final commands, exit codes, seed counts and input hashes |
| `reports/verification_*.log` | Captured final verification outputs |
| `README_R.md`, `README_PYTHON.md` | Detailed installation, commands and implementation-specific limits |
| `IMPLEMENTATION_SPEC.md` | Original build contract; this README and implementation READMEs identify deferred capabilities |

## Seed inventory

Both seed generators agree on council IDs, names, state labels, raw/canonical URLs and validation status for **540 source entries**:

| Source jurisdiction | Entries |
|---|---:|
| NSW | 128 |
| NT | 19 |
| QLD | 78 |
| SA | 68 |
| TAS | 29 |
| VIC | 79 |
| WA directory | 139 |

**472 entries have unvalidated direct website links. The 68 SA entries have association-directory detail links, not council website URLs, and remain `needs_resolution`.** Those reference links are retained in the extraction audit; the crawler refuses to treat them as council sites.

These are directory-source counts, not an official count of Australian LGAs. The WA directory includes Christmas and Cocos councils; membership/directories can include entities requiring scope review. No ABS code vintage, predecessor relationship or operating date has been invented. Supplement files can add historically sourced entities and resolve missing URLs with provenance.

The WA PDF has text outside its nominal page bounds. Expanded Poppler **layout** extraction recovers the full two-column table; ordinary extraction loses rows or splits URL characters. Both implementations check this against the independent source audit.

## Run sequence

Use this directory as the working directory for the examples. Production scripts resolve relative path arguments against this directory even when launched elsewhere.

1. **Install dependencies.** R: `Rscript install_r_dependencies.R` installs into `.r-library`. Python: `uv venv .venv-python`, then `uv pip install --python .venv-python/bin/python -r requirements-scraping.txt`. Offline WA seed extraction also requires Poppler `pdftotext` on PATH. R PDF packages may require system build libraries; see `README_R.md`.
2. **Inspect the existing registry and audit.** To regenerate offline with R: `Rscript crawl_council_reports.R seeds --input-dir data/lgas --output data/lgas/council_seeds.csv`. Keep your manually validated registry under a different filename so regeneration cannot overwrite approvals.
3. **Resolve missing entries and review historical scope.** Supply the documented seed-schema supplement. Resolve the SA directory references, previous council entities/domains, ACT and external-territory coverage as appropriate. Conflicting URLs require explicit reconciliation.
4. **Create a local copy of `crawler_config.json` with a genuine research contact.** Keep robots compliance enabled and begin with conservative budgets.
5. **Validate a small reviewed seed subset.** Both CLIs accept `validate-seeds --seeds PATH --output PATH --limit N --config PATH`. A successful HTTP check establishes accessibility, not organizational identity. Cross-host redirects require manual review.
6. **Run a bounded pilot, not the whole registry.** For example, once that ID has been validated:

   `Rscript crawl_council_reports.R crawl --seeds data/lgas/council_seeds_validated.csv --config crawler_config.local.json --output-dir data/crawl-r --council nsw-albury-city-council --max-pages 20 --start-year 2010`

   Python uses the same crawl arguments after `.venv-python/bin/python crawl_council_reports.py`, with a different output directory such as `data/crawl-python`.
7. **Review coverage and candidates before scaling.** `--all` is deliberate opt-in and cannot bypass unresolved/unvalidated seed gates. `--retry-failed` retries failed items; `--refresh` revisits stored frontier entries. Use `coverage` to export stored results without HTTP.

Do not run the two implementations against the same live output directory. Their SQLite schemas and locks are not interchangeable.

## What the implementations do

- Interpret reporting periods ending in 2010 onward, including 2009–10; default end year follows the system year.
- Discover relevant report/archive/publication links and bounded sitemaps, with explicit external-host allowlists.
- Enforce robots checks, pacing, retries, redirect scope, request/page/depth/file limits and explicit crawl scope.
- Download PDFs atomically, retain source provenance, hash/deduplicate content, resume interrupted work and recover missing/corrupt stored PDFs.
- Classify council identity, reporting period, annual/financial type and publication status from PDF evidence rather than trusting a link label.
- Require distinct financial-statement headings and numerical account rows for combined-report financial coverage; avoid treating contents pages, drafts, comparative years or unknown publication status as verified results.
- Export `report_manifest.csv`, `review_queue.csv` and `coverage.csv`, plus PDFs in `reports/` and a durable `crawl_state.sqlite` under the selected output directory.

The classifiers are conservative heuristics. Automatic verification requires a final marker in front matter, so genuine reports lacking that marker need human review. Do not interpret `verified` as a legal-authenticity guarantee, or `not_found` as proof that a report never existed.

## Remaining work before a national run

- Resolve the SA detail URLs and validate all selected seed websites.
- Reconcile current and historical councils rather than assuming the supplied directories cover every entity since 2010.
- Perform a representative real-site pilot and tune discovery against actual CMS/archive patterns.
- Manually handle JavaScript-only archives, OCR/scanned text, non-PDF reports, search forms, authenticated pages and historical archives. Automatic browser rendering/OCR/external search are not implemented.
- Review implementation differences: R defers waits above 60 seconds while Python honors the full Retry-After wait; sitemap strategies, heuristic details and request-budget accounting differ. Neither implementation provides an aggregate storage budget.

The offline baseline contains **18,360 cells**, all explicitly `not_crawled`. It is a tracking grid, not collected-report evidence, and unknown historical operating periods have not been labelled not-applicable.

## Verification

Tested locally with R 4.6.1 and Python 3.14.9. The final run passed **62 Python/cross-language tests**, plus all five R scripts (seed, classification, CLI, RStudio-style sourcing and HTTP integration). The integration fixtures exercise actual local HTTP requests, PDFs, SQLite persistence and repeat runs. The source-workflow tests run headlessly, not inside the RStudio GUI; see `README_R.md` for the Source/Console workflow.

```sh
PYTHONPATH=. .venv-python/bin/python -m pytest tests/python tests/integration -q
Rscript tests/R/test_seed.R
Rscript tests/R/test_classify.R
Rscript tests/R/test_cli.R
Rscript tests/R/test_rstudio.R
Rscript tests/R/test_integration.R
```

Set `TMPDIR` to a writable scratch directory before testing. Exact captured outputs and source hashes are in `reports/verification.json` and its referenced logs. No commits or parent-project dependency changes were made.
