#!/usr/bin/env bash
# Offline tests for dashboard-gather.sh. Run: ./scripts/gh/test-dashboard-gather.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${DASHBOARD_GATHER_SCRIPT:-$HERE/dashboard-gather.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fails=0
ok() { echo "ok   - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails + 1)); }
eq() { [[ "$2" == "$3" ]] && ok "$1" || fail "$1" "expected [$3] got [$2]"; }

out=$("$SCRIPT" --fixture-prs "$HERE/fixtures/prs-mixed.json" 2>"$T/err"); rc=$?
eq "fixture run exits 0" "$rc" "0"
bucket() { jq -r --argjson n "$1" '.repos[0].prs[] | select(.number==$n) | .bucket' <<<"$out"; }
eq "conflicting -> BLOCKER" "$(bucket 1)" "BLOCKER"
eq "changes requested -> back to impl" "$(bucket 2)" "back to impl"
eq "approved+green -> ready to merge" "$(bucket 3)" "ready to merge"
eq "review required+green -> needs you" "$(bucket 4)" "needs you"
eq "pending checks -> CI pending/stale" "$(bucket 5)" "CI pending/stale"
eq "failing CI -> BLOCKER" "$(bucket 6)" "BLOCKER"
eq "StatusContext FAILURE -> BLOCKER" "$(bucket 7)" "BLOCKER"
eq "StatusContext SUCCESS approved -> ready to merge" "$(bucket 8)" "ready to merge"
eq "changes requested + failing CI -> BLOCKER" "$(bucket 9)" "BLOCKER"
eq "conflicting + changes requested -> BLOCKER" "$(bucket 10)" "BLOCKER"
eq "StatusContext PENDING -> CI pending/stale" "$(bucket 11)" "CI pending/stale"
eq "no CI, empty review -> needs you" "$(bucket 33)" "needs you"
eq "shape keys" "$(jq -r '.repos[0].prs[0] | keys | join(",")' <<<"$out")" "bucket,isDraft,number,title"
eq "has generatedAt" "$(jq -r 'has("generatedAt")' <<<"$out")" "true"

# decision candidates (fixture mode)
dout=$("$SCRIPT" --fixture-decisions "$HERE/fixtures/decisions.json" 2>"$T/err"); rc=$?
eq "decisions fixture exits 0" "$rc" "0"
for k in blocked-issue changes-requested awaiting-merge; do
  eq "kind $k appears once" "$(jq -r --arg k "$k" '[.decisions[] | select(.kind==$k)] | length' <<<"$dout")" "1"
done
eq "total decisions (failing-CI approved PR excluded)" "$(jq -r '.decisions | length' <<<"$dout")" "3"
eq "all contexts non-empty" "$(jq -r '[.decisions[] | .context | length > 0] | all' <<<"$dout")" "true"
eq "decision shape keys" "$(jq -r '.decisions[0] | keys | join(",")' <<<"$dout")" "context,kind,ref,repo,title"
eq "context has comment text" "$(jq -r '.decisions[] | select(.kind=="blocked-issue") | .context | contains("approve the renewal")' <<<"$dout")" "true"
eq "context has linked ref" "$(jq -r '.decisions[] | select(.kind=="blocked-issue") | .context | contains("#41")' <<<"$dout")" "true"
kref() { jq -c --arg k "$1" '[.decisions[] | select(.kind==$k) | .ref]' <<<"$dout"; }
eq "blocked-issue ref" "$(kref blocked-issue)" "[40]"
eq "changes-requested ref" "$(kref changes-requested)" "[41]"
eq "awaiting-merge refs" "$(kref awaiting-merge)" "[42]"
eq "prs fixture still has decisions array" "$(jq -r '.decisions | type' <<<"$("$SCRIPT" --fixture-prs "$HERE/fixtures/prs-mixed.json")")" "array"

# a failing repo must not abort the run: fake gh that fails for repo "bad"
mkdir -p "$T/bin"
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$*" == *"/bad"* ]]; then echo "boom" >&2; exit 1; fi
echo '[]'
GH
chmod +x "$T/bin/gh"
echo '[{"repo":"bad","board":1},{"repo":"good","board":2}]' >"$T/cfg.json"
out=$(PATH="$T/bin:$PATH" "$SCRIPT" --config "$T/cfg.json" 2>/dev/null); rc=$?
eq "failing repo exits 0" "$rc" "0"
eq "failing repo has error" "$(jq -r '.repos[0] | has("error")' <<<"$out")" "true"
eq "next repo still reported" "$(jq -r '.repos[1] | "\(.repo):\(.prs|length)"' <<<"$out")" "good:0"

# issue-list failure must not drop that repo's PR decisions, and must be visible
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" == "issue list" ]]; then
  if [[ "$*" == *"/noissues"* ]]; then echo "issues disabled" >&2; exit 1; fi
  echo '[{"number":7,"title":"blocked thing","body":"b","comments":[]}]'; exit 0
fi
echo '[{"number":9,"title":"pr nine","body":"x","comments":[],"isDraft":false,"reviewDecision":"CHANGES_REQUESTED","mergeable":"MERGEABLE","statusCheckRollup":[]}]'
GH
echo '[{"repo":"noissues","board":1},{"repo":"fine","board":2}]' >"$T/cfg2.json"
out=$(PATH="$T/bin:$PATH" "$SCRIPT" --config "$T/cfg2.json" 2>/dev/null); rc=$?
eq "issue failure exits 0" "$rc" "0"
eq "failing-issues repo keeps PR decision" "$(jq -c '[.decisions[] | select(.repo=="noissues") | .kind]' <<<"$out")" '["changes-requested"]'
eq "failing-issues repo carries decisionsError" "$(jq -r '.repos[0] | .decisionsError | contains("issue list failed")' <<<"$out")" "true"
eq "failing-issues repo still has prs" "$(jq -r '.repos[0].prs | length' <<<"$out")" "1"
eq "other repo unaffected" "$(jq -c '[.decisions[] | select(.repo=="fine") | .kind] | sort' <<<"$out")" '["blocked-issue","changes-requested"]'
eq "other repo has no decisionsError" "$(jq -r '.repos[1] | has("decisionsError")' <<<"$out")" "false"

# malformed PR JSON with exit 0 must isolate to that repo, not abort the run
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" == "issue list" ]]; then echo '[]'; exit 0; fi
if [[ "$*" == *"/garbled"* ]]; then echo 'not json {'; exit 0; fi
echo '[]'
GH
echo '[{"repo":"garbled","board":1},{"repo":"fine","board":2}]' >"$T/cfg3.json"
out=$(PATH="$T/bin:$PATH" "$SCRIPT" --config "$T/cfg3.json" 2>/dev/null); rc=$?
eq "malformed PR json exits 0" "$rc" "0"
eq "malformed repo has error" "$(jq -r '.repos[0] | has("error")' <<<"$out")" "true"
eq "malformed repo has empty prs" "$(jq -r '.repos[0].prs | length' <<<"$out")" "0"
eq "repo after malformed one still reported" "$(jq -r '.repos[1] | "\(.repo):\(.prs|length):\(has("error"))"' <<<"$out")" "fine:0:false"

[[ $fails -eq 0 ]] && { echo "all passed"; exit 0; } || { echo "$fails failed"; exit 1; }
