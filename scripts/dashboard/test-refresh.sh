#!/usr/bin/env bash
# Offline tests for refresh.sh. Run: bash scripts/dashboard/test-refresh.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fx="$here/../gh/fixtures"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

printf '#!/usr/bin/env bash\necho "{\\"options\\":[\\"x\\",\\"y\\"],\\"preferred\\":0,\\"why\\":\\"w\\"}"\n' > "$tmp/fake"
chmod +x "$tmp/fake"

# (a) local sink with fixtures: both headers, a known PR number, atomic (no stray temp files)
out="$tmp/sub/dir/index.html"
CLAUDE_BIN="$tmp/fake" bash "$here/refresh.sh" --sink local --out "$out" \
  --fixture-prs "$fx/prs-mixed.json" --fixture-decisions "$fx/decisions.json" 2>"$tmp/a.err"; rc=$?
if [ "$rc" = 0 ] && [ -s "$out" ] && grep -q "PRs pending" "$out" && grep -q "Decisions for you" "$out" \
   && grep -q "#33" "$out" \
   && [ -z "$(ls "$tmp/sub/dir" | grep -v '^index.html$')" ]; then ok a; else bad a; fi

# (b) gather repo-error still renders the "data unavailable" note
mkdir -p "$tmp/bin"
printf '#!/usr/bin/env bash\necho boom >&2; exit 1\n' > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
echo '[{"repo":"bad","board":1}]' > "$tmp/cfg.json"
out_b="$tmp/b.html"
PATH="$tmp/bin:$PATH" CLAUDE_BIN="$tmp/fake" bash "$here/refresh.sh" --config "$tmp/cfg.json" --out "$out_b" 2>/dev/null; rc=$?
if [ "$rc" = 0 ] && grep -q "data unavailable" "$out_b"; then ok b; else bad b; fi

# (c) hanging CLAUDE_BIN is killed by the watchdog; page still written, recs empty
printf '#!/usr/bin/env bash\nsleep 30\n' > "$tmp/slow"; chmod +x "$tmp/slow"
out_c="$tmp/c.html"
start=$SECONDS
RECOMMEND_TIMEOUT=1 CLAUDE_BIN="$tmp/slow" bash "$here/refresh.sh" --out "$out_c" \
  --fixture-prs "$fx/prs-mixed.json" --fixture-decisions "$fx/decisions.json" 2>/dev/null; rc=$?
el=$((SECONDS - start))
if [ "$rc" = 0 ] && [ -s "$out_c" ] && grep -q "PRs pending" "$out_c" && [ "$el" -lt 20 ]; then ok c; else bad c; echo "  rc=$rc elapsed=$el"; fi

# (c2) recs actually flow into the page when recommend works (so (c)'s empty recs is meaningful)
if grep -q 'class="why"' "$out"; then ok c2-recs-present; else bad c2-recs-present; fi
if ! grep -q 'class="why"' "$out_c"; then ok c3-recs-empty-on-timeout; else bad c3-recs-empty-on-timeout; fi

# (e) recommend child must not inherit the caller's stdin (tty when run manually).
# Caller stdin is an open pipe that never closes; stub exits 7 unless its stdin hits EOF (/dev/null).
printf '#!/usr/bin/env bash\nread -t 2 x; [ $? -eq 1 ] || exit 7\necho "{\\"options\\":[\\"x\\",\\"y\\"],\\"preferred\\":0,\\"why\\":\\"w\\"}"\n' > "$tmp/stdin-stub"
chmod +x "$tmp/stdin-stub"
out_e="$tmp/e.html"
sleep 8 | CLAUDE_BIN="$tmp/stdin-stub" bash "$here/refresh.sh" --out "$out_e" \
  --fixture-prs "$fx/prs-mixed.json" --fixture-decisions "$fx/decisions.json" 2>/dev/null
if grep -q 'class="why"' "$out_e"; then ok e-recommend-stdin-detached; else bad e-recommend-stdin-detached; fi

# (d) artifact sink stub fails non-zero
bash "$here/refresh.sh" --sink artifact --out "$tmp/d.html" --fixture-prs "$fx/prs-mixed.json" 2>"$tmp/d.err"; rc=$?
if [ "$rc" != 0 ] && grep -q "not yet wired" "$tmp/d.err"; then ok d; else bad d; fi

exit $fail
