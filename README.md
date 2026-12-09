# CLEA2026.04

## Scraping

- Council report crawlers live in `fogo/scraping/`. Start with [crawl_council_reports.R](fogo/scraping/crawl_council_reports.R) or [crawl_council_reports.py](fogo/scraping/crawl_council_reports.py). See the [scraping guide](fogo/scraping/README.md) for setup and commands.
- [Local report mining and PDF conversion](fogo/lga-local/README.md) live in `fogo/lga-local/`. [FOGO rollout research scripts](fogo/search-fetch/R/) live in `fogo/search-fetch/R/`.

## Curve fitting and data filling

Run these scripts from `fogo/curve-fitting/` so they can find their input CSVs.

- [fill_fogo_council_data.R](fogo/curve-fitting/fill_fogo_council_data.R) estimates missing council bin systems and waste composition shares using Census features.
- [fit_residual_curves.R](fogo/curve-fitting/fit_residual_curves.R) fits residual (red-bin) waste share against years since FOGO rollout.

See the [FOGO project guide](fogo/README.md) and [municipal growth guide](municipal-growth/README.md) for the other workflows.
