#!/usr/bin/env bash
# Usage: ./pdf2md.sh ./xxx/yyy/pdfs   ->   writes ./xxx/yyy/markdown/...
set -uo pipefail

IN="${1:?Usage: $0 <path/to/pdfs>}"
IN="${IN%/}"
[[ -d "$IN" ]] || { echo "Not a directory: $IN" >&2; exit 1; }

OUT="$(dirname "$IN")/markdown"
MIN_CHARS="${MIN_CHARS:-50}"            # below this = "no text extracted"
VLM_MODEL="${VLM_MODEL:-smoldocling}"   # SmolDocling, 256M params

# Count real text chars, ignoring whitespace and image placeholders
text_chars() {
  sed 's/<!-- image -->//g' "$1" 2>/dev/null | tr -d '[:space:]' | wc -c
}

converted=0; skipped=0; failed=0

while IFS= read -r -d '' pdf; do
  rel="${pdf#"$IN"/}"
  md="$OUT/${rel%.*}.md"
  stem="$(basename "${rel%.*}")"

  if [[ -e "$md" ]]; then
    skipped=$((skipped + 1)); continue
  fi

  tmp="$(mktemp -d)"
  produced="$tmp/$stem.md"

  echo "==> $rel"

  # Pass 1: standard pipeline, text layer only (fast)
  docling --to md --pipeline standard --no-ocr --output "$tmp" "$pdf" >/dev/null 2>&1

  if [[ ! -s "$produced" ]] || (( $(text_chars "$produced") < MIN_CHARS )); then
    echo "    little/no text -> retrying with VLM ($VLM_MODEL)"
    rm -rf "$tmp"/*
    docling --to md --pipeline vlm --vlm-model "$VLM_MODEL" --output "$tmp" "$pdf" >/dev/null 2>&1
  fi

  if [[ -s "$produced" ]]; then
    mkdir -p "$(dirname "$md")"
    mv "$produced" "$md"      # only appears once fully written, so reruns are safe
    converted=$((converted + 1))
  else
    echo "    FAILED: $rel" >&2
    failed=$((failed + 1))
  fi

  rm -rf "$tmp"
done < <(find "$IN" -type f -iname '*.pdf' -print0 | sort -z)

echo "Done. converted=$converted skipped=$skipped failed=$failed"
