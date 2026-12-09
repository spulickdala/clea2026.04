#!/usr/bin/env bash
# Usage: ./pdf2md.sh ./xxx/yyy/pdfs   ->   writes ./xxx/yyy/markdown/...
# Env:   JOBS=4  parallel docling processes (default: min(4, cores))
#        MIN_CHARS=50  VLM_MODEL=smoldocling
set -uo pipefail

IN="${1:?Usage: $0 <path/to/pdfs>}"
IN="${IN%/}"
[[ -d "$IN" ]] || { echo "Not a directory: $IN" >&2; exit 1; }

CORES="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
DEFAULT_JOBS=$(( CORES < 4 ? CORES : 4 ))

export IN
export OUT="$(dirname "$IN")/markdown"
export MIN_CHARS="${MIN_CHARS:-50}"            # below this = "no text extracted"
export VLM_MODEL="${VLM_MODEL:-smoldocling}"   # SmolDocling, 256M params
JOBS="${JOBS:-$DEFAULT_JOBS}"
# Split CPU threads between jobs so docling/torch don't oversubscribe cores
export THREADS=$(( CORES / JOBS > 0 ? CORES / JOBS : 1 ))

# Per-run status log; each worker appends one line (small O_APPEND writes are atomic)
STATUS="$(mktemp -d)"
export STATUS_LOG="$STATUS/results"
: > "$STATUS_LOG"
trap 'rm -rf "$STATUS"' EXIT
trap 'echo "Interrupted." >&2; exit 130' INT TERM

# Count real text chars, ignoring whitespace and image placeholders
text_chars() {
  sed 's/<!-- image -->//g' "$1" 2>/dev/null | tr -d '[:space:]' | wc -c
}

convert_one() {
  local pdf="$1" rel md stem tmp produced
  rel="${pdf#"$IN"/}"
  md="$OUT/${rel%.*}.md"
  stem="$(basename "${rel%.*}")"

  if [[ -e "$md" ]]; then
    echo skipped >> "$STATUS_LOG"; return 0
  fi

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  produced="$tmp/$stem.md"

  # Pass 1: standard pipeline, text layer only (fast)
  docling --to md --pipeline standard --no-ocr --num-threads "$THREADS" \
    --output "$tmp" "$pdf" >/dev/null 2>&1

  if [[ ! -s "$produced" ]] || (( $(text_chars "$produced") < MIN_CHARS )); then
    echo "==> $rel: little/no text -> retrying with VLM ($VLM_MODEL)"
    rm -rf "$tmp"/*
    docling --to md --pipeline vlm --vlm-model "$VLM_MODEL" --num-threads "$THREADS" \
      --output "$tmp" "$pdf" >/dev/null 2>&1
  else
    echo "==> $rel"
  fi

  if [[ -s "$produced" ]]; then
    mkdir -p "$(dirname "$md")"
    mv "$produced" "$md"      # only appears once fully written, so reruns are safe
    echo converted >> "$STATUS_LOG"
  else
    echo "    FAILED: $rel" >&2
    echo failed >> "$STATUS_LOG"
  fi
}
export -f text_chars convert_one

find "$IN" -type f -iname '*.pdf' -print0 | sort -z \
  | xargs -0 -n1 -P "$JOBS" bash -c 'convert_one "$1"' _

converted=$(grep -c '^converted$' "$STATUS_LOG" || true)
skipped=$(grep -c '^skipped$' "$STATUS_LOG" || true)
failed=$(grep -c '^failed$' "$STATUS_LOG" || true)
echo "Done. converted=$converted skipped=$skipped failed=$failed"
(( failed == 0 ))
