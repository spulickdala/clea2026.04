# Council waste and FOGO

Run each workflow from its own folder so its relative paths resolve to its local inputs and outputs.

| Folder | Workflow |
| --- | --- |
| [scraping](scraping/README.md) | R and Python council report crawlers, with report conversion and waste-profile extraction in [parsing](scraping/parsing/README_WASTE_PIPELINE.md) |
| [lga-local](lga-local/README.md) | Local council report miner and Docling conversion, with saved runs in `out/` |
| [search-fetch](search-fetch/WORKER_PROTOCOL.md) | Council rollout research, evidence review and mapping. Scripts live in `R/`. Formerly `search_fetch/`. |
| [curve-fitting](curve-fitting/ML_context.md) | Census feature preparation, bin system and waste-share estimates, and residual curve fitting. Formerly `curve fitting/`. |
| [workbook-review](workbook-review/) | Council audits, workbook inputs and review exports in `outputs/`. Formerly `rebuild/`. |

The report parser uses the municipal model’s Hybrid growth CSV as its default council roster. Use `--roster` to supply another file. [Default council roster](../municipal-growth/model/hybrid%20growth.csv)

Git ignores downloaded crawl reports and SQLite state, saved local miner runs in `lga-local/out/`, and the research corpus in `search-fetch/markdown/`. Those files are local to this checkout.
