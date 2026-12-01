#!/usr/bin/env bash
set -euo pipefail

# Bootstrap crewmates on a machine: generate adapters + set CREWMATES_HOME.
# Usage: ./setup.sh   (run from anywhere; idempotent)

cd "$(cd "$(dirname "$0")" && pwd)"

command -v bun >/dev/null 2>&1 || {
  echo "bun is required. Install: curl -fsSL https://bun.sh/install | bash" >&2
  exit 1
}

bun run generate

ZSHRC="$HOME/.zshrc"
if ! grep -q 'CREWMATES_HOME' "$ZSHRC" 2>/dev/null; then
  printf '\nexport CREWMATES_HOME="%s"\n' "$(pwd)" >> "$ZSHRC"
  echo "added CREWMATES_HOME to $ZSHRC — restart your shell"
else
  echo "CREWMATES_HOME already in $ZSHRC"
fi

# Wire ticket-loop hooks into ~/.claude/settings.json (validated, atomic,
# timestamped backup). Refuses to touch an invalid settings file.
SETTINGS="$HOME/.claude/settings.json"
if command -v jq >/dev/null 2>&1; then
  ./scripts/hooks/wire.sh "$SETTINGS" "$(pwd)"
else
  echo "skip hooks: jq not installed" >&2
fi

echo "done: adapters in ~/.claude/agents and ~/.config/opencode/agent; hooks in $SETTINGS"
