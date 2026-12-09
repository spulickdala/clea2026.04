# Council waste policy pipeline

Run this **on the server** from `fogo/scraping/parsing`. The defaults follow the script location. Crawler data comes from `../data/crawl-r-national` and the council roster from `../../../municipal-growth/model/hybrid growth.csv`. Older server layouts with `scraping/` beside `model/` still use `../../model/hybrid growth.csv`. Use `--roster` for other locations.

## Setup

```sh
uv venv --python 3.12 .venv-waste
uv pip install --python .venv-waste/bin/python -r requirements-waste.txt
```

Docling performs OCR and table extraction locally. Its first conversion may need to download model artifacts. For an offline machine, provision the Docling model cache before running conversion. `mine` and `status` do not import or load Docling, but run them in the **same environment**: the recorded conversion identity includes the installed Docling package versions and relevant configuration.

Install Hermes on the remote server and sign in **as the account that runs the job**:

```sh
hermes auth add openai-codex --no-browser
```

Hermes uses that profile's OAuth credentials; the pipeline does not need an API key. Configure an enabled model ID via `--model` or `WASTE_LLM_MODEL`. The examples below use `gpt-6.2-sol`; substitute an available model if necessary. No report content is transmitted by `convert` or `status`. `mine` sends selected Markdown passages to the chosen provider. Hermes may retain sessions on the server; use an appropriate server profile and retention policy. The tool-free invocation requires a Hermes version with `chat --format stream-json` and explicit empty `--toolsets` support.

## Bounded server pilot

```sh
.venv-waste/bin/python waste_pipeline.py status
.venv-waste/bin/python waste_pipeline.py convert --council nsw-inner-west-council --limit 5
.venv-waste/bin/python waste_pipeline.py mine --council nsw-inner-west-council \
  --profiles ../data/crawl-r-national/parsed/pilot-inner-west \
  --model gpt-6.2-sol --max-requests 3
```

`--limit` takes the first N paths in the selected set, including cache hits; it is not an ongoing work quota. For a representative pilot, raise it or omit it to convert all PDFs for the chosen council. `--max-requests` caps new extraction requests; cache hits and documents with no keyword hits do not count toward that cap. A deliberately small conversion pilot can still return a nonzero `mine` exit because some linked PDFs are unconverted; check its JSON counters and pilot CSV. The pilot does not overwrite production profiles.

## Full and recurring server runs

```sh
.venv-waste/bin/python waste_pipeline.py convert
.venv-waste/bin/python waste_pipeline.py mine --model gpt-6.2-sol
.venv-waste/bin/python waste_pipeline.py status
```

Rerun the same commands whenever the crawler adds PDFs or updates the manifest. `status` only checks file metadata and checkpoint state; never sends excerpts. Commands serialize themselves per `--parsed` root. The crawler should finish a file using an atomic rename when possible; conversion defers new/changed files whose modification or change timestamps are under the 30-second settling window. New PDFs with no usable manifest link can convert but are not sent to the model (`awaiting_manifest` in the console summary). A later manifest update makes them eligible. If the manifest changes while being read, rerun.

`--reports`, `--manifest`, `--parsed` and `--roster` override locations independently. The default HTTP alternative is not used unless selected explicitly: `mine --backend http --base-url <Chat-Completions API root> --model <model>`, with a bearer credential in `WASTE_LLM_API_KEY` if needed. Keyless HTTP is permitted on loopback only; other endpoints require HTTPS. Prefer initial runs with a request cap and monitor provider quotas.

## Output and status

- `parsed/markdown/<relative-name>.pdf.md`: one standalone Markdown file per PDF; its adjacent `.pages.json` records 1-based physical PDF page numbers.
- `parsed/profiles/<council_id>.json`: one profile per manifest council, with report-level statuses, organics events, as-printed waste facts, documents, and quoted evidence. Evidence `file` is relative to the corpus root and `page` is the physical PDF page. `fuzzy` denotes a whitespace/Unicode-normalized match, not a guessed paraphrase; `not_found` never supports a policy finding. The headline date is for the standard household FOGO service, not a trial, announcement, partial rollout or garden-only collection. An operational mention without a launch date can provide an upper bound when dated; missing evidence is not a negative finding.
- `parsed/lga_status.csv`: one row per 2025 roster code, including unmatched and unincorporated entries, with separate match, processing and policy fields. `mined` means the currently linked documents are processed, including documents yielding no keyword hits; it does not assert exhaustive historical coverage. Counts are per deduplicated council document, not all crawler rows. Use `--aliases` with a `lga_code,council_id` CSV for reviewed one-to-one mappings. The CSV keeps ambiguous matches unassigned. `--profiles` defaults the status output to that directory; `--status-csv` explicitly overrides it.
- Keep `parsed/conversion.sqlite3`, `parsed/mining.sqlite3`, the extraction cache and profile `_run-summary.json` between runs. An unchanged run uses file metadata and SQLite; it does not reopen finished PDFs or Markdown/page sidecars, call the model again, or rewrite unchanged profile JSON. These local files include report-derived content; back them up and control access. Changing conversion tooling/settings invalidates conversion results; changing model, reasoning or extraction schema invalidates mining, not conversion. Failed jobs are retried on a later run. A failed or unfinished run can leave partial profiles; check `lga_status.csv` and the command exit status before downstream use.

### Verification on fixtures

```sh
.venv-waste/bin/python -B -m unittest discover -v
WASTE_TEST_DOCLING=1 .venv-waste/bin/python -B -m unittest test_waste_convert.RealDoclingTests -v
```

These tests use synthetic data and fake extraction responses. No production inputs or live OAuth calls are needed for tests.
