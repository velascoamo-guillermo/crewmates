#!/usr/bin/env bash
# recommend.sh <data.json> -> recommendations.json on stdout.
# Asks a cheap headless model for options per decision, keeps only entries that
# satisfy recommend.schema.json. Any failure degrades to {"byRef":{}} (exit 0).
set -euo pipefail

data="${1:-}"
if [ -z "$data" ] || [ ! -r "$data" ]; then
  echo "usage: recommend.sh <data.json>" >&2
  exit 2
fi

claude_bin="${CLAUDE_BIN:-claude}"
model="claude-haiku-5-5"
tmo="${RECOMMEND_TIMEOUT:-60}"
# Run claude from a fixed folder so its transcripts land under a named project
# (launchd starts us in /, which Claude Code files under ~/.claude/projects/-).
run_dir="${RECOMMEND_CWD:-$HOME/.local/state/projects-dashboard}"
tbin=""
command -v timeout >/dev/null 2>&1 && tbin="timeout"
[ -z "$tbin" ] && command -v gtimeout >/dev/null 2>&1 && tbin="gtimeout"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
echo '{}' > "$work/by.json"
mkdir -p "$run_dir"

# jq predicate mirroring recommend.schema.json
valid_filter='
  type=="object"
  and (.options|type=="array" and length>=2 and length<=3 and all(.[]; type=="string" and length>0))
  and (.preferred|type=="number" and .==floor and .>=0)
  and (.preferred < (.options|length))
  and (.why|type=="string" and length>0)'

count="$(jq '(.decisions // []) | length' "$data" 2>/dev/null || echo 0)"
i=0
while [ "$i" -lt "$count" ]; do
  jq -c ".decisions[$i]" "$data" > "$work/dec.json"
  key="$(jq -r '"\(.repo)#\(.ref)"' "$work/dec.json")"
  prompt="$(jq -r '"You advise on ONE pending decision. Use only the context given; do not state facts about PR or CI status.\nDecision: \(.title)\nKind: \(.kind)\nContext: \(.context)\n\nReply with ONLY a JSON object: {\"options\": [2 or 3 short strings], \"preferred\": <0-based index into options>, \"why\": \"<one line>\"}"' "$work/dec.json")"

  out=""
  if out="$(cd "$run_dir" && ${tbin:+$tbin "$tmo"} "$claude_bin" -p --model "$model" "$prompt" 2>/dev/null)"; then
    # strip optional markdown fences, then parse
    cleaned="$(printf '%s' "$out" | sed -e '/^```/d')"
    if rec="$(printf '%s' "$cleaned" | jq -c "select($valid_filter) | {options, preferred, why}" 2>/dev/null)" && [ -n "$rec" ]; then
      jq --arg k "$key" --argjson r "$rec" '. + {($k): $r}' "$work/by.json" > "$work/by.new" && mv "$work/by.new" "$work/by.json"
    fi
  fi
  i=$((i + 1))
done

jq -c '{byRef: .}' "$work/by.json"
