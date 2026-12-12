#!/usr/bin/env bash
# Offline tests for ci-wait.sh. Run: ./scripts/gh/test-ci-wait.sh
#
# Design: ci-wait.sh resolves the PR head SHA with one `gh pr view`, then polls
# `gh run list --commit <sha> --json ... --jq <expr>` until every workflow run
# for that SHA is completed. The fake gh serves one fixture per poll from
# $FX_DIR/poll-N.json (the last one repeats) and applies the REAL --jq
# expression with jq, so a wrong expression fails the tests. A fixture holding
# the word FAIL makes that poll's gh call fail. gh never reaches GitHub. Needs jq.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CI_WAIT_SCRIPT:-$HERE/ci-wait.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"
cat >"$T/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$GH_LOG"
if [[ "$1 $2" == "pr view" ]]; then echo "$FX_HEAD"; exit 0; fi
if [[ "$1 $2" == "pr checks" ]]; then echo "pr checks must not be used" >&2; exit 97; fi
if [[ "$1 $2" == "run list" ]]; then
  n=$(($(cat "$FX_DIR/count" 2>/dev/null || echo 0) + 1)); echo "$n" >"$FX_DIR/count"
  f="$FX_DIR/poll-$n.json"; [[ -f $f ]] || f="$(ls "$FX_DIR"/poll-*.json | sort -V | tail -1)"
  grep -q FAIL "$f" && { echo "gh: HTTP 403 rate limit" >&2; exit 1; }
  expr=""
  while [[ $# -gt 0 ]]; do [[ "$1" == "--jq" ]] && expr="$2"; shift; done
  if [[ -n "$expr" ]]; then jq -r "$expr" "$f"; else cat "$f"; fi
  exit 0
fi
exit 1
FAKE
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" GH_LOG="$T/gh.log" FX_DIR="$T/fx" FX_HEAD="abc123"
export CI_WAIT_INTERVAL=0

fails=0
ok() { echo "ok   - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails + 1)); }
eq() { [[ "$2" == "$3" ]] && ok "$1" || fail "$1" "expected [$3] got [$2]"; }
has() { [[ "$2" == *"$3"* ]] && ok "$1" || fail "$1" "[$3] not in [$2]"; }

run() { echo "{\"databaseId\":$1,\"status\":\"$2\",\"conclusion\":\"$3\",\"workflowName\":\"CI\"}"; }
# polls <json-array-or-FAIL>...: one fixture per poll
polls() {
  rm -rf "$FX_DIR" "$GH_LOG"; mkdir -p "$FX_DIR"; local i=0
  for p in "$@"; do i=$((i + 1)); echo "$p" >"$FX_DIR/poll-$i.json"; done
  unset CI_WAIT_TIMEOUT CI_WAIT_NO_RUN_TIMEOUT
}
call() { out="$("$SCRIPT" "$@" 2>&1)"; rc=$?; calls="$(grep -c '^run list' "$GH_LOG" 2>/dev/null || true)"; }

polls "[$(run 1 completed success)]"; call 42
eq "all runs green exits 0" "$rc" 0
has "asks for the PR head sha" "$(cat "$GH_LOG")" "pr view 42"
has "lists runs by that commit" "$(cat "$GH_LOG")" "--commit abc123"
[[ "$(cat "$GH_LOG")" == *"pr checks"* ]] && fail "never uses pr checks" || ok "never uses pr checks"

# The run stays in_progress while only its first job exists (the later job is
# not created yet): a checks-level watcher would call that green.
polls "[$(run 1 in_progress '')]" "[$(run 1 in_progress '')]" "[$(run 1 completed success)]"; call 42
eq "waits while the run is in progress, then green" "$rc" 0
eq "polled until completion" "$calls" 3

polls "[$(run 1 completed failure)]"; call 42
[[ $rc -ne 0 ]] && ok "failed run exits non-zero" || fail "failed run exits non-zero" "rc=$rc"
has "names the failed run id" "$out" "1"

polls "[$(run 1 completed success),$(run 2 completed cancelled)]"; call 42
[[ $rc -ne 0 ]] && ok "cancelled run is not green" || fail "cancelled run is not green" "rc=$rc"

polls "[$(run 1 completed success),$(run 2 queued '')]" "[$(run 1 completed success),$(run 2 completed success)]"; call 42
eq "waits for every run of the sha" "$rc" 0
eq "second run polled to completion" "$calls" 2

polls "[$(run 1 completed success),$(run 2 completed skipped)]"; call 42
eq "skipped run counts as green" "$rc" 0

polls "[]" "[]" "[$(run 1 completed success)]"; call 42
eq "waits for a run to appear" "$rc" 0
eq "polled until the run appeared" "$calls" 3

polls "[]"; CI_WAIT_NO_RUN_TIMEOUT=0 call 42
eq "no run for the sha: exit 2" "$rc" 2

polls "FAIL" "[$(run 1 completed success)]"; call 42
eq "a failed gh call is retried, not treated as red" "$rc" 0

polls "[$(run 1 in_progress '')]"; CI_WAIT_TIMEOUT=0 call 42
eq "overall timeout: exit 124" "$rc" 124

polls "[$(run 1 completed success)]"; call
eq "works without a PR argument" "$rc" 0

grep -q -- '--interval' "$SCRIPT" && grep -q 'run watch\|pr checks' "$SCRIPT" && fail "no gh watch loops in the script" || ok "no gh watch loops in the script"

echo; [[ $fails -eq 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
