#!/usr/bin/env bash
# Offline tests for artifact-sink.sh (CLAUDE_BIN always stubbed). Run: bash scripts/dashboard/test-artifact-sink.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

html="$tmp/page.html"; echo '<title>t</title><h1>hi</h1>' > "$html"
# Stub: records its args + stdin; prints a URL on stdout.
cat > "$tmp/stub" <<STUB
#!/usr/bin/env bash
echo "\$*" > "$tmp/args"
cat > "$tmp/stdin"
echo "Published: https://claude.ai/artifact/NEWURL123"
STUB
chmod +x "$tmp/stub"

# (a) no stored URL -> create path, URL saved
export XDG_CONFIG_HOME="$tmp/cfg"
urlf="$tmp/cfg/projects-dashboard/artifact-url"
CLAUDE_BIN="$tmp/stub" bash "$here/artifact-sink.sh" "$html" 2>/dev/null; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$urlf" 2>/dev/null)" = "https://claude.ai/artifact/NEWURL123" ] \
   && cat "$tmp/args" "$tmp/stdin" | grep -qi 'create' && ! cat "$tmp/args" "$tmp/stdin" | grep -q 'artifact/OLD'; then ok a-create-saves-url; else bad a-create-saves-url; fi

# (b) stored URL -> update path passes that URL, file untouched
echo "https://claude.ai/artifact/OLD456" > "$urlf"
CLAUDE_BIN="$tmp/stub" bash "$here/artifact-sink.sh" "$html" 2>/dev/null; rc=$?
if [ "$rc" = 0 ] && cat "$tmp/args" "$tmp/stdin" | grep -q 'https://claude.ai/artifact/OLD456' \
   && [ "$(cat "$urlf")" = "https://claude.ai/artifact/OLD456" ]; then ok b-update-passes-url; else bad b-update-passes-url; fi

# (c) publisher fails -> non-zero, stored URL not clobbered
printf '#!/usr/bin/env bash\nexit 3\n' > "$tmp/fail"; chmod +x "$tmp/fail"
CLAUDE_BIN="$tmp/fail" bash "$here/artifact-sink.sh" "$html" 2>/dev/null; rc=$?
if [ "$rc" != 0 ] && [ "$(cat "$urlf")" = "https://claude.ai/artifact/OLD456" ]; then ok c-failure-nonzero; else bad c-failure-nonzero; fi

# (d) create succeeds but no URL in output -> non-zero, nothing saved
rm -f "$urlf"
printf '#!/usr/bin/env bash\ncat >/dev/null\necho "done"\n' > "$tmp/nourl"; chmod +x "$tmp/nourl"
CLAUDE_BIN="$tmp/nourl" bash "$here/artifact-sink.sh" "$html" 2>/dev/null; rc=$?
if [ "$rc" != 0 ] && [ ! -e "$urlf" ]; then ok d-no-url-fails; else bad d-no-url-fails; fi

exit $fail
