#!/usr/bin/env bash
# artifact-sink.sh <html-path>
# Publishes skeleton-less dashboard HTML (render.ts --fragment) to a private Artifact via a
# headless `claude -p` session that holds the Artifact tool. The Artifact URL is stored at
# ${XDG_CONFIG_HOME:-$HOME/.config}/projects-dashboard/artifact-url:
#   present -> update that URL in place; absent -> create a new Artifact and store its URL.
# Non-zero exit on any failure so refresh.sh can fall back to the local sink.
set -euo pipefail

html="${1:-}"
if [ -z "$html" ] || [ ! -r "$html" ]; then
  echo "usage: artifact-sink.sh <html-path>" >&2
  exit 2
fi

claude_bin="${CLAUDE_BIN:-claude}"
urlfile="${XDG_CONFIG_HOME:-$HOME/.config}/projects-dashboard/artifact-url"
url_re='https://claude\.ai/artifact/[A-Za-z0-9_-]+'

stored=""
if [ -s "$urlfile" ]; then
  stored="$(grep -Eo "$url_re" "$urlfile" | head -n1 || true)"
fi

if [ -n "$stored" ]; then
  prompt="Use your Artifact tool to UPDATE the existing private Artifact at ${stored} (pass this url so the same URL is kept; do not create a new one). The complete page content is provided on stdin: publish it verbatim as the artifact HTML, skeleton-less (no doctype/html/head/body). Reply with only the artifact URL."
else
  prompt="Use your Artifact tool to CREATE a new private Artifact (create, not update). The complete page content is provided on stdin: publish it verbatim as the artifact HTML, skeleton-less (no doctype/html/head/body). Reply with only the resulting artifact URL."
fi

out="$("$claude_bin" -p "$prompt" < "$html")" || {
  echo "artifact-sink: publish failed" >&2
  exit 1
}

url="$(printf '%s\n' "$out" | grep -Eo "$url_re" | head -n1 || true)"
if [ -z "$url" ]; then
  echo "artifact-sink: publish returned no artifact URL" >&2
  exit 1
fi

if [ -z "$stored" ]; then
  mkdir -p "$(dirname "$urlfile")"
  printf '%s\n' "$url" > "$urlfile"
fi
echo "artifact-sink: published $url" >&2
