---

editor_options: 
  markdown: 
    wrap: 72
---

# R crawler (independent implementation)

## External report downloads

`crawler_config.local.json` now enables `allow_external_report_downloads`.
Likely report PDFs and document endpoints linked from council pages may be
downloaded from any public HTTP(S) host, without adding each CDN to
`allowed_external_hosts`. General HTML crawling remains council-scoped.
External HTML viewers may resolve explicit download links or embedded documents
within `max_external_document_depth` (default 2); unrelated external navigation
and external sitemaps are not recursively crawled. This does not render JavaScript.

The R transport checks every destination/redirect against public IPv4/IPv6
addresses, rejects local/private/reserved destinations and URL credentials,
pins a validated DNS address in curl, disables proxies and connection reuse, and
retains TLS verification. The installer now includes `ipaddress` and `curl`.
DNS errors and blocked/budget-limited documents remain visible in review output.

Limits are `max_external_documents_per_council` (100 queued external document/
viewer URLs) and `max_external_download_bytes_per_council` (524288000 response
body bytes/allocation per council), in addition to existing file, page, depth
and redirect limits. Counters persist in each R output database across runs.
Failed/interrupted transfers conservatively consume their reserved response
allocation; successful responses refund unused allocation. This is a response
body budget, not a measurement of HTTP/TLS wire traffic. Increase the configured
limits and use `retry_failed = TRUE` if deliberate further collection is needed.

Previously scope-blocked pages are requeued once when the new policy is first
used (and when its budgets change), so normal resume can discover their reports
without a blanket `refresh`. Seed redirects have a separate option described below. The supplied
`crawler_config.json` template defaults this option to false for compatibility;
your local config has it enabled. Re-source `crawl_council_reports.R` in an
existing RStudio session before running the same crawl command again.

Tests: `Rscript tests/R/test_external_reports.R` exercises actual local HTTP
across fictional hosts through a test-only resolver seam. No production option
allows bypassing the private-network checks.

## All-council runner and seed redirects

Open `runner.R` and click **Source** to validate the full source registry,
write checked/ready/needs-attention CSVs under `data/lgas`, then crawl all ready
councils into `data/crawl-r-national`. Each invocation defaults to one batch of
250 frontier items per council. Failed and unresolved seeds are reported and
excluded rather than preventing valid councils from running. Re-sourcing starts
another validation/batch; `run_all_councils(revalidate = FALSE)` reuses the checked
registry. Set `options(council.runner.autorun = FALSE)` before sourcing to load
without network activity. The Albury pilot remains an explicit
`run_council_pilot()` call, not the default.

Your local config enables `allow_seed_redirects`. Validation follows public
HTTP(S) redirects across schemes and hosts within the existing redirect limit,
with the same DNS/address-pinning and private-network protections even if
external report downloads are disabled. Only a successful final response gets
`validated` status and an updated `canonical_url`; `seed_url` remains literal
source evidence. R writes redirect edges to `<validation-output>_redirects.csv`
(without the original `.csv` extension) and summarizes successful chains in
notes. Failed redirects revoke stale validated status for that checked seed.
This option does not broaden ordinary HTML crawl scope. Accessibility and a
redirect chain still do not prove the final site is the council's official site;
review destinations. The default config template keeps this option false for
backwards compatibility. See `README_RUNNER.md` for the Source workflow.

Requirements: R 4.6.1 was tested on macOS arm64; R \>= 4.3 should work. Python 3 standard library is used only by the local HTTP test fixture, never by the production crawler. Run from any directory: path arguments without a leading slash are resolved relative to this scraping directory. Use /usr/local/bin/Rscript if that is your R installation.

Setup (project-local; no global R library changes): /usr/local/bin/Rscript install_r_dependencies.R

## Running from RStudio

Open `crawl_council_reports.R` and click **Source** (or **Source with Echo**). This loads the functions and the project-local packages without starting a crawl, changing your working directory, consuming unrelated command-line arguments, or closing your R session on an error. It also works with an explicit `source("/full/path/to/scraping/crawl_council_reports.R")` from another directory.

Use `run_council_reports()` in the Console. Option names use underscores instead of CLI hyphens, and switches use TRUE/FALSE. NULL options are omitted.

``` r
# Offline: regenerate candidates into a separate file for inspection.
seeds <- run_council_reports(
  "seeds",
  input_dir = "data/lgas",
  output = "data/lgas/council_seeds_regenerated.csv"
)
View(seeds)

# Offline: inspect existing state, or produce an uncrawled coverage grid.
coverage <- run_council_reports(
  "coverage",
  output_dir = "data/crawl-r",
  start_year = 2010
)
View(coverage)

# Network: only after preparing your contact config and validated seeds.
run_council_reports(
  "crawl",
  seeds = "data/lgas/council_seeds_validated.csv",
  config = "crawler_config.local.json",
  output_dir = "data/crawl-r",
  council = "nsw-albury-city-council",
  max_pages = 20,
  start_year = 2010
)
```

`seeds`, `validate-seeds`, and `coverage` return data frames invisibly for assignment/inspection; `crawl` returns its output-directory path. `usage()` lists the commands. Existing Rscript commands below still work. Seed validation, explicit crawl scope, robots checks and other safety gates are unchanged.

The installer writes to .r-library beside this file. It probes CRAN binaries, then builds source when R 4.6 binaries are unavailable. Source builds of pdftools require Poppler C++ headers and qpdf requires libjpeg; on the tested Mac, Homebrew poppler and jpeg-turbo headers under /opt/homebrew were already present. The installer configures local source-build flags when it finds those headers. Install these system development libraries yourself if absent; the script does not run brew or modify global R packages.

Local-only seed extraction (the compiled shared registry already exists at data/lgas/council_seeds.csv): /usr/local/bin/Rscript crawl_council_reports.R seeds --input-dir data/lgas --output "$TMPDIR/r-council-seeds.csv"
  /usr/local/bin/Rscript crawl_council_reports.R coverage --seeds "$TMPDIR/r-council-seeds.csv" --output-dir "\$TMPDIR/r-council-coverage" --start-year 2010 --end-year 2010

The seed command also writes r-council-seeds_audit.csv beside its output. It reads local NSW, VIC, TAS, NT, SA and QLD HTML plus the supplied WA PDF. Poppler's `pdftotext` executable is required for WA extraction: expanded layout bounds recover both table columns and all 139 WA-source rows without guessing names or URLs. Ordinary PDF text extraction clips columns or splits glyphs; the source audit is in reports/wa_pdf_source_audit.json. The R and Python seed generators agree on all 540 identities, names, raw/canonical URLs, states and validation statuses: NSW 128, NT 19, QLD 78, SA 68, TAS 29, VIC 79, WA-source 139. There are 472 unvalidated direct website links and 68 unresolved SA directory entries. These are source counts, not a verified historical national council universe. The WA source includes Christmas and Cocos councils with external-territory caveats. ACT, predecessor councils and other coverage gaps need a manually sourced supplement using the exact seed CSV columns. Supply it using --supplement PATH. Conflicting URLs for the same ID are not silently preferred.

Network validation is opt-in, limited, robot-aware and rejects cross-origin redirects; it will not turn association directory entries into council domains: /usr/local/bin/Rscript crawl_council_reports.R validate-seeds --seeds "$TMPDIR/r-council-seeds.csv" --output "$TMPDIR/r-validated-seeds.csv" --limit 1 --config "\$TMPDIR/my-crawler-config.json"

Create that config copy with your actual contact first; alternatively validation accepts --user-agent as an override. Validation checks accessibility within approved scope, not legal or organizational identity. Review the source and destination manually.

Before a live crawl, review and approve seed URLs manually, and edit a COPY of crawler_config.json with a real contact in user_agent. The supplied config deliberately refuses crawling until its placeholder is replaced. Never run the whole registry for a smoke test. For a selected approved ID: /usr/local/bin/Rscript crawl_council_reports.R crawl --seeds "$TMPDIR/r-validated-seeds.csv" --config "$TMPDIR/my-crawler-config.json" --output-dir "$TMPDIR/r-crawl" --council nsw-albury-city-council --max-pages 20
  /usr/local/bin/Rscript crawl_council_reports.R coverage --seeds "$TMPDIR/r-validated-seeds.csv" --output-dir "\$TMPDIR/r-crawl" --start-year 2010 --end-year 2026

The CLI also supports --limit N or explicitly --all, --retry-failed and --refresh. Without --council, --limit or --all it refuses to crawl. The selected seeds must have a nonempty canonical_url and validated status when require_validated_seeds is true. An existing output directory contains reports/ SHA-256 PDF blobs, report_manifest.csv, review_queue.csv, coverage.csv and crawl_state.sqlite. Never share an output directory with the Python crawler or simultaneous R jobs. A lock directory prevents concurrent writers; if a process was killed, check it is no longer running before removing r-crawler.lock. Reruns preserve the SQLite frontier and provenance, and re-fetch missing/corrupt PDFs.

Safety and coverage: requests are sequential; robots is requested per origin and failure is closed, including blocked redirects. Every request, retry, robot fetch and PDF download is host-throttled. Redirect hops are explicitly scoped to the seed origin or configured allowed_external_hosts. Sitemaps from robots and sitemap indexes have size, page and depth caps. HTTP 429/5xx retries parse numeric and HTTP-date Retry-After. Waits over 60 seconds stop that request as deferred/failed rather than retrying early; wait for the recorded interval before using --retry-failed. Python instead waits for the full interval. Discoveries use relevant links and MIME/signature inspection (extensionless PDFs work). PDF text must identify the council and primary year; drafts, unknown publication status and generic finance mentions do not certify coverage. Automatic verification requires an explicit final marker (including revised final reports); genuine reports without one remain for human review. Combined annual/financial rows share a blob only with distinct statement headings and numerical account rows. The classifiers are heuristics, not publication-authenticity guarantees. Missing/corrupt files do not remain verified in coverage. Unresolved, blocked, unfinished, and review candidates remain visible. The two implementations share CSV schemas but have different internal databases, request-budget accounting and heuristic details.

Manual limitations: no OCR for scanned PDFs, JavaScript-rendered archives, authenticated pages, DOC/DOCX interpretation, historical name matching, exhaustive site-wide search, or automatic verification of official domains. Unsupported document formats receive review rows if linked/fetched; unknown/unlinked formats and documents absent from discovered pages still need manual searching. Year/front-matter heuristics err towards review; neither not_found nor any seed count proves a national historical inventory. confirmed_not_yet_published is not asserted automatically. Use the supplement CSV, review_queue.csv and audit file to resolve gaps manually.

Tests (synthetic local HTTP only; no council HTTP calls): /usr/local/bin/Rscript tests/R/test_seed.R /usr/local/bin/Rscript tests/R/test_classify.R /usr/local/bin/Rscript tests/R/test_cli.R /usr/local/bin/Rscript tests/R/test_rstudio.R /usr/local/bin/Rscript tests/R/test_integration.R

All test outputs live under R's temporary directory, not data/lgas or Python paths. The fixture server uses Python's standard-library HTTP server solely to exercise this R crawler.
