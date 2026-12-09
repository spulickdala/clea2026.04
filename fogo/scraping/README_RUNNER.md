# RStudio all-council runner

Open `runner.R` and click **Source**, or run `Rscript runner.R` from the scraping directory. This now starts the all-council workflow: validate the full registry, write ready/needs-attention lists, and crawl every validated council. It is no longer Albury-only. This is an explicit live network action and can take substantial time.

The runner loads the crawler itself and reads `crawler_config.local.json` without rewriting it. That config enables public seed redirects and external report downloads. HTTP-to-HTTPS and cross-host seed redirects are followed within the existing redirect limit; private destinations and unsafe schemes remain blocked. Only a successful final response updates canonical_url; seed_url is preserved. Redirects show accessibility, not proof of council ownership, so review changed destinations. Your robots setting and request delay are retained.

The default is one batch of up to 250 frontier items per ready council, using the existing SQLite state in `data/crawl-r-national`. Failed/unresolved seeds go to a separate CSV and do not prevent ready councils from running. Re-Source to revalidate and run another batch. There is no infinite retry loop. Per-document/count/byte limits and manual-review requirements still apply.

For custom calls, load without automatically starting:

```r
options(council.runner.autorun = FALSE)
source("runner.R")
# Validate the complete source registry and run one batch per ready council.
result <- run_all_councils()

# Continue using the existing checked registry without repeating validation.
result <- run_all_councils(revalidate = FALSE)

# Optional: several bounded batches in one invocation.
result <- run_all_councils(revalidate = FALSE, max_batches = 3L)

# The earlier Albury-only pilot remains available explicitly.
pilot <- run_council_pilot()
```

Paths resolve relative to the scraping project. National output is `data/crawl-r-national`; the optional pilot still uses `data/crawl-r`. Do not run simultaneous writers against an output directory. An existing lock stops the national runner before validation; review stale locks rather than deleting a live writer's lock.

Registry files under `data/lgas`:
- `council_seeds_checked.csv`: all checked candidates, original source URL and final canonical URL/status.
- `council_seeds_checked_redirects.csv`: R redirect audit, including rejected redirect edges.
- `council_seeds_ready.csv`: validated, nonempty destinations used for crawling.
- `council_seeds_needing_attention.csv`: failed/unresolved entries to review.

Revalidation regenerates these files from `council_seeds.csv`, but never modifies that original source registry. Add lasting manual seed corrections to the selected source/supplement rather than only editing a generated ready list. Merely updating the runner did not start a national crawl.

## Evidence and limitations

- `runner_summary.json`: checked/ready/attention counts, manifest paths/counts and frontier status for the national runner. Its downloaded-file count is a manifest count, not a fresh file hash audit. The optional pilot additionally verifies file hashes and PDF parsing.
- `runner_frontier.csv`: queued/incomplete/failed URLs and reasons.
- `runner_seed_candidate.csv` and `runner_seed_validated.csv`: optional pilot seed provenance and validation (not used by the national runner).
- `report_manifest.csv`, `review_queue.csv`, `coverage.csv`, `reports/`: crawler outputs.

The live Albury pilot on November 25, 2026 ended with 85 valid PDF files, 88 manifest rows, 149 done frontier entries, no queued entries and 17 incomplete entries due to remaining excluded external links. There were zero automatically verified manifest rows. Candidate classification and reporting years remain heuristic: downloaded bytes are not proof of complete historical annual/financial coverage. Some downloads are other report types or older years. Some PDFs emitted Poppler `Invalid Font Weight` diagnostics but still parsed; these diagnostics were not suppressed.

Only Albury was tested live. This is not national completion, and no classification restrictions were relaxed merely to make the pilot look successful. Earlier offline `reports/verification.json` describes its own historical test run, not this later live collection.

## Tests

`Rscript tests/R/test_runner_national.R` checks full-registry validation, failed/ready separation, all-council batch scope, resume and the default Source action without council requests. `Rscript tests/R/test_seed_redirects.R` uses real synthetic cross-host HTTP to test redirect handling and private-target rejection. `Rscript tests/R/test_runner.R` retains optional pilot checks. Synthetic test PDFs are separate from live downloads; no nationwide live run is implied by passing tests.
