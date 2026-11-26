# Australian council report crawler — implementation contract

## Scope and execution boundary

Build two independently runnable implementations: R first, plus Python. Both collect annual reports and annual financial statements for reporting periods ending in 2010 onward (including 2009–10). Compile the supplied seed sources before any council network requests. Do not launch a nationwide crawl during development. Use local fixture HTTP servers for integration tests; any live smoke run must be explicitly bounded and follow seed compilation.

Inputs: existing HTML files and `walga_lgas.pdf` in `data/lgas/`; do not modify them. Some sources may contain directory detail URLs instead of council URLs or incomplete client-side data. Record unresolved entries honestly; never invent websites, ABS codes, historical relationships, or national completeness.

Historical/predecessor councils, ACT and external territory coverage must have a manual supplement path and clear unresolved coverage notes. Existing seed directories alone are not a verified historical national universe.

## Ownership for parallel development

- Python agent: `src/python/`, `tests/python/`, `crawl_council_reports.py`, `requirements-scraping.txt`, `README_PYTHON.md`; owns generation of `data/lgas/council_seeds.csv` and `data/lgas/seed_extraction_audit.csv` from real supplied inputs. No modifications of R or shared contract files.
- R agent: `src/R/`, `tests/R/`, `crawl_council_reports.R`, `install_r_dependencies.R`, `README_R.md`; seed extraction command outputs to a separate test/scratch destination during development, never overwrites the canonical seed CSV. No modifications of Python or shared contract files.
- Parent: this specification, shared `crawler_config.json`, final README, integration/parity validation and fixes after agent completion.
- Do not commit, use other agents, modify Hermes configuration, print credentials, change parent pyproject.toml, or alter unrelated project files.

## CLI contract (both languages)

Use subcommands `seeds`, `validate-seeds`, `crawl`, `coverage` and `--help`. All paths are explicit or resolved relative to the scraping project, not dependent on process working directory.

- `seeds --input-dir data/lgas --output data/lgas/council_seeds.csv [--supplement PATH]`: local-only extraction, deterministic CSV, audit trail; no HTTP. HTML links may need source-specific context. PDF extraction dependency must fail clearly if missing rather than silently dropping WA.
- `validate-seeds --seeds PATH --output PATH --limit N`: opt-in network validation of already-written seeds; do not mark directory URLs as official council domains merely because they return 200.
- `crawl --seeds PATH --config crawler_config.json --output-dir PATH [--council ID] [--limit N] [--max-pages N] [--start-year 2010] [--end-year YEAR] [--retry-failed] [--refresh]`: requires existing registry, explicit selected scope, safe defaults. Refuse nationwide run unless `--all` is given. Refuse unresolved council seeds instead of crawling association/government directories as councils. Persist state under output-dir; R and Python outputs must be separate.
- `coverage --seeds PATH --output-dir PATH [--start-year 2010] [--end-year YEAR]`: emit matrix from stored crawl/report state, including unvisited and unresolved seeds.

Seed CSV ordered columns (blank for unknown):
`council_id,council_name,state_territory,lga_code,lga_code_year,seed_url,canonical_url,source_file,source_reference,active_from,active_to,predecessor_ids,successor_ids,validation_status,notes`

Stable ID: lowercase state + `-` + ASCII lowercase name slug; retain Council/Shire/etc rather than different language-specific name reductions. Preserve source names. Deduplicate only with explicit council identity (not solely hostname). Multiple source references may be semicolon-separated. UTF-8 CSV with proper quoting. Preserve extracted seed_url exactly; put URL normalization only in canonical_url. Unknown web destinations get `needs_resolution`; direct links get `unvalidated`; successful opt-in validation `validated`; problems `failed`. Supplement file uses same CSV schema and allows additional council entities/old domains with provenance, not silent overwrite.

## Shared configuration

Use the parent-provided crawler_config.json. Support year range, descriptive configurable user agent, per-host delay, request timeout, retry bounds, max pages/depth/file size, explicit allowed external hosts, conservative per-host concurrency (sequential is acceptable), seed approval requirement. Same JSON values/semantics in both languages. `end_year: null` means system current year, not a hardcoded year.

## Discovery and safety

Prioritize annual report/financial statement/publications/governance/archive links and pagination. Fetch robots rules before crawling each origin; honor rules and Retry-After. Default fail closed on robots access/network/server errors, 404 robots means absent. Robots redirects require safety bounds. Sitemap and sitemap index discovery with bounded size/depth. Scope only explicit seed origin and explicitly allowed external hosts; no arbitrary offsite expansion or unsafe schemes. Normalize fragments for queue dedupe, retain meaningful query parameters. Check each redirect hop against scope (a documented explicit seed-validation redirect policy is separate). Apply rate limiting to every request including retries, robots and downloads. Exponential backoff and request/byte/page budgets. Do not bypass blocks, authentication or CAPTCHAs. Exhausted crawl budget is incomplete, never not-found.

## Document processing

Discover document endpoints regardless of extension; inspect MIME and signature. Download PDFs atomically, validate real PDF readability, extract text. Record unsupported formats rather than pretending PDF support covers them. Hash content SHA-256; one stored blob may have many provenance associations. Stable reruns do not duplicate reports/downloads; removed/corrupt local files trigger recovery, not false completion.

Classify from URL/link/title AND PDF text. Identify council using council-name evidence (allow transparent normalized variants), primary reporting period, annual/financial type, draft/final/revised status. Use front matter to avoid mistaking comparative years for primary reporting year. One combined PDF can satisfy annual + financial only with substantive financial statement evidence. Generic mentions of finance/audit are insufficient. Unreadable/scanned/ambiguous/mismatched-council PDFs remain review candidates, never verified. Drafts must not satisfy verified coverage. Store source evidence and all candidate links even when no year is confidently known. Handle PDF parsing errors without crashing entire crawl. OCR/browser rendering may be explicit opt-in integrations or manual-review fallbacks, but do not silently claim they ran.

Manifest ordered columns:
`document_id,council_id,council_name,state_territory,period_label,period_start_year,period_end_year,report_type,document_status,verification_status,source_page_url,discovered_url,final_url,local_path,sha256,content_type,downloaded_at,evidence,error`

`report_type`: annual_report, financial_report, unknown. Combined document has two rows sharing hash/file. `verification_status`: verified, needs_review, rejected, download_failed. document_status: final, draft, revised, unknown (unknown may require review; no inferred audit approval).

Coverage ordered columns:
`council_id,council_name,state_territory,period_end_year,report_type,status,document_ids,notes`

Statuses: verified_standalone, verified_combined, needs_review, not_found, blocked_or_failed, crawl_incomplete, not_crawled, not_applicable, confirmed_not_yet_published. Only use not_found when bounded relevant frontier actually exhausted without unresolved failed pages; confirmed_not_yet_published requires explicit evidence and is never inferred from date. Not applicable must use known operating dates, not guesses. Unresolved seeds are visible rather than discarded.

Outputs under --output-dir: reports/ (PDF blobs), report_manifest.csv, coverage.csv, review_queue.csv, crawl_state.sqlite. SQLite internal schema can differ, but CSV columns and behavior must match. Separate provenance, frontier and document content; update transactionally. Persist failed attempts, limits, errors, redirects, sources and last status. Detect conflicting simultaneous writer/run; no sharing a live database between implementations.

## Tests and completion

Use TDD vertical slices: observe failing behavioral test, implement, rerun. Build real local HTTP integration fixtures (clearly synthetic TEST data, never report them as real collected data). Tests: source extraction including PDF, year parsing 2009–10/2010–11/comparative years, council mismatch, combined financial evidence, draft exclusion, redirects/scope, robots disallow, 429 retries, page budget status, duplicate content/provenance, persistent resume, failed retry, corrupt/missing PDF recovery, CSV schema and CLI argument errors. Test default no-network/no-implicit-full-crawl behavior.

Run actual CLIs and tests, not just syntax checks. Report exact commands/counts, dependency environment, paths and limitations. R must run independently rather than shell out to the Python crawler. Add reproducible dependency installation without changing global environments. Do not represent missing functionality as completed. Produce a usable, tested baseline and explicitly list manual fallback limitations.
