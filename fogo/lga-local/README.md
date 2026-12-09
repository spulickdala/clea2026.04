# LGA waste policy miner: local version

Same crawler and filters as the main repo, but PDFs are converted **in-process with
Docling**: no docling-serve and no HTTP. Built to run on an Apple Silicon Mac.

## Setup (macOS)

```bash
cd fogo/lga-local
python3.12 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python -m unittest discover -s tests      # about 10 s, no network
```

The first conversion downloads the Docling models from Hugging Face (a few GB for a VLM).

## Run

```bash
# 1. Smoke test: 2 councils, 3 PDFs each (required by AGENTS.md before a full run)
python -u lga_waste_miner.py fetch --council "Albury City Council" \
    --council "Bega Valley Shire Council" --limit 3 2>&1 | tee -a out/run.log

# 2. Full run (re-running resumes; finished documents are skipped)
python -u lga_waste_miner.py fetch 2>&1 | tee -a out/run.log
```

Output goes to `out/`: `documents.json`, `fetch_log.jsonl`, `pdfs/`, `markdown/`.
To move an existing run over, copy its `out/` folder here. Saved PDFs are reused,
not downloaded again.

## Pipelines

| Option | What it does | Speed |
|---|---|---|
| `--pipeline standard` (default) | Layout model + the PDF's own text layer, accurate table model, OCR only on scanned/image regions | Fast. Best for digital PDFs, which most annual reports are |
| `--pipeline vlm --vlm-model nanonets` | Nanonets-OCR2 3B (MLX) reads every page as an image | Slower. Better on scans and odd layouts |
| `--vlm-model qwen` | Qwen2.5-VL 3B (MLX) | similar |
| `--vlm-model gemma12b` / `pixtral12b` | 12B models (MLX), fit in 48 GB | much slower |

Any name from `docling.datamodel.vlm_model_specs` also works, e.g. `--vlm-model NANONETS_OCR2_TRANSFORMERS`.
Each document records the converter it used in the `converter` field of `documents.json`.

## Why is it slow? (check this first)

- `grep -c "queue full" out/run.log`. If that's 0 or rare, conversion is waiting on the
  **crawler** (≥1 s per request per site), not on Docling. Raise `--council-workers` (e.g. 8).
- If the queue is often full, conversion is the bottleneck: raise `--workers` and `--batch-size`.
- VLMs work on the **GPU** (Activity Monitor → Window → GPU History), generating text one token
  at a time per page. Low CPU is expected; expect tens of seconds per page.

## Parallelism

- `--council-workers 4`: councils crawled at once (≥1 s between requests to the same host).
- `--workers 2`: PDFs converting at once. Each worker loads its own models (~3 GB for
  `standard`, ~7 GB for a 3B VLM). On a 48 GB Mac, `--workers 4` is reasonable for `standard`.
- `--batch-size 16`: pages per model batch in the standard pipeline. Raise it if the GPU is idle.
- `--queue-size 0`: no limit (default); crawling never waits for conversion. Set N to pause crawling while N PDFs are waiting.
- `--threads 8`: CPU threads per converter.
- `--sequential`: one council at a time, each PDF converted before the next download.
- `--document-timeout 3600`: give up on one PDF after N seconds (marked `convert_failed`, file kept).

Retrying failed conversions: `--force` re-downloads and reconverts everything it meets,
so for a few failures it's simpler to remove those entries from `documents.json` and re-run.
