#!/usr/bin/env bash
# Usage: ./pdf2md_serve.sh ./xxx/yyy/pdfs   ->   writes ./xxx/yyy/markdown/...
# Talks to a running docling-serve instance (models stay loaded in the server).
#
# Env:   DOCLING_URL=http://localhost:5001   server base URL
#        JOBS=8           concurrent requests (server decides actual parallelism)
#        MIN_CHARS=50     below this = "no text extracted" -> retry with VLM
#        VLM_FORM='vlm_pipeline_model=smoldocling'
#                         form field selecting the VLM. Newer servers deprecate
#                         vlm_pipeline_model; use e.g. 'vlm_pipeline_preset=granite_docling'
#        TIMEOUT=600      per-request timeout in seconds
set -uo pipefail

IN="${1:?Usage: $0 <path/to/pdfs>}"
IN="${IN%/}"; export IN
[[ -d "$IN" ]] || { echo "Not a directory: $IN" >&2; exit 1; }

for cmd in curl jq; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done

export DOCLING_URL="${DOCLING_URL:-http://localhost:5001}"
DOCLING_URL="${DOCLING_URL%/}"
export OUT="${OUT_DIR:-$(dirname "$IN")/markdown}"; OUT="${OUT%/}"   # override with OUT_DIR=...
export MIN_CHARS="${MIN_CHARS:-50}"
export VLM_FORM="${VLM_FORM:-vlm_pipeline_model=smoldocling}"
export TIMEOUT="${TIMEOUT:-600}"
JOBS="${JOBS:-8}"

curl -fsS --max-time 10 "$DOCLING_URL/health" >/dev/null 2>&1 || {
  echo "Can't reach docling-serve at $DOCLING_URL (is it running?)" >&2
  exit 1
}

STATUS="$(mktemp -d)"
export STATUS_LOG="$STATUS/results"
: > "$STATUS_LOG"
trap 'rm -rf "$STATUS"' EXIT

# MATCH_BY_NAME=1: treat a PDF as done if ANY .md with the same filename exists
# anywhere under OUT (use when existing output doesn't mirror the PDF folder layout)
export NAME_INDEX="$STATUS/existing_names"
: > "$NAME_INDEX"
if [[ -n "${MATCH_BY_NAME:-}" && -d "$OUT" ]]; then
  find "$OUT" -type f -name '*.md' | sed 's|.*/||' | sort -u > "$NAME_INDEX"
  echo "MATCH_BY_NAME: indexed $(wc -l < "$NAME_INDEX") existing .md filenames under $OUT"
fi
trap 'echo "Interrupted." >&2; exit 130' INT TERM

# Count real text chars, ignoring whitespace and image placeholders
text_chars() {
  sed 's/<!-- image -->//g' "$1" 2>/dev/null | tr -d '[:space:]' | wc -c
}

# api_convert <pdf> <out.md> <pass: text|vlm>
# Returns 0 and writes markdown to out.md on success.
api_convert() {
  local pdf="$1" out="$2" pass="$3" resp
  local -a opts
  if [[ "$pass" == "text" ]]; then
    opts=(-F pipeline=standard -F do_ocr=false)
  else
    opts=(-F pipeline=vlm -F "$VLM_FORM")
  fi

  resp="$(mktemp)"
  if ! curl -fsS --max-time "$TIMEOUT" -X POST "$DOCLING_URL/v1/convert/file" \
        -F "files=@${pdf};type=application/pdf" \
        -F from_formats=pdf -F to_formats=md \
        -F image_export_mode=placeholder \
        "${opts[@]}" -o "$resp" 2>"$resp.err"; then
    echo "    request error ($pass): $(head -c 300 "$resp.err")" >&2
    rm -f "$resp" "$resp.err"; return 1
  fi

  if jq -e '.status == "success" or .status == "partial_success"' "$resp" >/dev/null 2>&1; then
    jq -r '.document.md_content // empty' "$resp" > "$out"
    rm -f "$resp" "$resp.err"; return 0
  fi
  echo "    server reported failure ($pass): $(jq -c '.errors // .detail // .status' "$resp" 2>/dev/null | head -c 300)" >&2
  rm -f "$resp" "$resp.err"; return 1
}

convert_one() {
  local pdf="$1" rel md tmp produced
  rel="${pdf#"$IN"/}"
  md="$OUT/${rel%.*}.md"

  if [[ -e "$md" ]] || { [[ -n "${MATCH_BY_NAME:-}" ]] && grep -Fxq -- "$(basename "${rel%.*}").md" "$NAME_INDEX"; }; then
    [[ -n "${DEBUG:-}" ]] && echo "-- skip (exists): $md"
    echo skipped >> "$STATUS_LOG"; return 0
  fi
  [[ -n "${DEBUG:-}" ]] && echo "-- not found, will convert: $md   (cwd: $PWD)"

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  produced="$tmp/out.md"

  # Pass 1: standard pipeline, text layer only (fast)
  if api_convert "$pdf" "$produced" text \
     && [[ -s "$produced" ]] && (( $(text_chars "$produced") >= MIN_CHARS )); then
    echo "==> $rel"
  else
    echo "==> $rel: little/no text -> retrying with VLM"
    rm -f "$produced"
    api_convert "$pdf" "$produced" vlm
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
export -f text_chars api_convert convert_one

find "$IN" -type f -iname '*.pdf' -print0 | sort -z \
  | xargs -0 -n1 -P "$JOBS" bash -c 'convert_one "$1"' _

converted=$(grep -c '^converted$' "$STATUS_LOG" || true)
skipped=$(grep -c '^skipped$' "$STATUS_LOG" || true)
failed=$(grep -c '^failed$' "$STATUS_LOG" || true)
echo "Done. converted=$converted skipped=$skipped failed=$failed"
(( failed == 0 ))
