#!/usr/bin/env bash
DIR="${1:-.}"   # directory to check (default: current)
MAX=250
INTERVAL=30
WIDTH=40

while true; do
  count=$(find "$DIR" -mindepth 1 -maxdepth 1 -type d | wc -l)
  (( count > MAX )) && count=$MAX
  pct=$(( count * 100 / MAX ))
  filled=$(( count * WIDTH / MAX ))
  bar=$(printf '%*s' "$filled" '' | tr ' ' '#')
  printf '\r[%-*s] %3d%% (%d/%d) %s' "$WIDTH" "$bar" "$pct" "$count" "$MAX" "$(date +%T)"
  (( count >= MAX )) && { echo; echo "Done!"; break; }
  sleep "$INTERVAL"
done
