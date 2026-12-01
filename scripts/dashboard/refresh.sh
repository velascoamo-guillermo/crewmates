#!/usr/bin/env bash
# refresh.sh [--config PATH] [--sink local|artifact] [--out PATH]
#            [--fixture-prs PATH] [--fixture-decisions PATH]
# Pipeline: gather -> recommend (watchdogged) -> render -> sink.
# Exit 0 whenever a page was produced; a failed/slow recommend degrades to empty recs.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gather="$here/../gh/dashboard-gather.sh"

usage() {
  echo "usage: refresh.sh [--config PATH] [--sink local|artifact] [--out PATH] [--fixture-prs PATH] [--fixture-decisions PATH]" >&2
  exit 2
}

sink="local"
out="${XDG_DATA_HOME:-$HOME/.local/share}/projects-dashboard/index.html"
gather_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --sink) [ $# -ge 2 ] || usage; sink="$2"; shift 2 ;;
    --out) [ $# -ge 2 ] || usage; out="$2"; shift 2 ;;
    --config|--fixture-prs|--fixture-decisions)
      [ $# -ge 2 ] || usage; gather_args+=("$1" "$2"); shift 2 ;;
    *) usage ;;
  esac
done

case "$sink" in local|artifact) ;; *) echo "refresh: unknown sink '$sink'" >&2; usage ;; esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 1. gather
if ! "$gather" ${gather_args[@]+"${gather_args[@]}"} > "$work/data.json" 2> "$work/gather.err"; then
  cat "$work/gather.err" >&2
  echo "refresh: gather failed" >&2
  exit 1
fi

# 2. recommend, bash-native watchdog (macOS has no timeout/gtimeout).
#    set -m gives the background job its own process group so the kill reaps children too.
tmo="${RECOMMEND_TIMEOUT:-60}"
empty='{"byRef":{}}'
echo "$empty" > "$work/recs.json"
set -m
bash "$here/recommend.sh" "$work/data.json" > "$work/recs.try" 2>/dev/null </dev/null &
rpid=$!
(
  sleep "$tmo"
  kill -TERM -- "-$rpid" 2>/dev/null || true
) >/dev/null 2>&1 &
wpid=$!
if wait "$rpid" 2>/dev/null; then
  if jq -e '.byRef | type == "object"' "$work/recs.try" >/dev/null 2>&1; then
    cp "$work/recs.try" "$work/recs.json"
  fi
else
  echo "refresh: recommend failed or timed out; continuing without recommendations" >&2
fi
kill -TERM -- "-$wpid" 2>/dev/null || kill "$wpid" 2>/dev/null || true
wait "$wpid" 2>/dev/null || true
set +m

write_local() {
  bun "$here/render.ts" "$work/data.json" "$work/recs.json" > "$work/page.html"
  [ -s "$work/page.html" ] || { echo "refresh: render produced no output" >&2; exit 1; }
  local dir tmpout
  dir="$(dirname "$out")"
  mkdir -p "$dir"
  tmpout="$(mktemp "$dir/.index.XXXXXX")"
  cat "$work/page.html" > "$tmpout"
  mv "$tmpout" "$out"
  echo "refresh: wrote $out" >&2
}

# 3+4. render -> sink
case "$sink" in
  local)
    write_local
    ;;
  artifact)
    if bun "$here/render.ts" --fragment "$work/data.json" "$work/recs.json" > "$work/fragment.html" \
       && [ -s "$work/fragment.html" ] && bash "$here/artifact-sink.sh" "$work/fragment.html" </dev/null; then
      echo "refresh: published to artifact" >&2
    else
      echo "refresh: warning: artifact sink failed; falling back to local sink" >&2
      write_local
    fi
    ;;
esac
