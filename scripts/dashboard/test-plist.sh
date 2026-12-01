#!/usr/bin/env bash
# Tests for install-schedule.sh --dry-run. Run: bash scripts/dashboard/test-plist.sh
# Never calls launchctl.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

plist="$tmp/out.plist"
bash "$here/install-schedule.sh" --dry-run > "$plist" 2>"$tmp/err"; rc=$?
if [ "$rc" = 0 ] && [ -s "$plist" ]; then ok dry-run; else bad dry-run; fi

if plutil -lint "$plist" >/dev/null 2>&1; then ok lint; else bad lint; fi
if grep -q "refresh.sh" "$plist"; then ok refresh-ref; else bad refresh-ref; fi
if grep -q "<key>StartCalendarInterval</key>" "$plist" && grep -q "<key>Hour</key>" "$plist"; then ok calendar; else bad calendar; fi
if grep -q "<key>StartInterval</key>" "$plist"; then ok interval; else bad interval; fi
if grep -q "<key>PATH</key>" "$plist" && grep -q "projects-dashboard" "$plist" && grep -q "StandardErrorPath" "$plist"; then ok env-logs; else bad env-logs; fi
if grep -q "@[A-Z_]*@" "$plist"; then bad no-placeholders; else ok no-placeholders; fi

if grep -A1 "<key>PATH</key>" "$plist" | grep -q "\.local/bin"; then ok path-local-bin; else bad path-local-bin; fi

# special chars in paths must not corrupt the plist
mkdir -p "$tmp/a&b|c"
HOME="$tmp/a&b|c" bash "$here/install-schedule.sh" --dry-run > "$tmp/s.plist" 2>/dev/null
if plutil -lint "$tmp/s.plist" >/dev/null 2>&1 && grep -q "a&amp;b|c" "$tmp/s.plist"; then ok special-chars; else bad special-chars; fi

# custom interval and hour flow through
bash "$here/install-schedule.sh" --dry-run --interval 7200 --hour 9 > "$tmp/c.plist" 2>/dev/null
if grep -q "<integer>7200</integer>" "$tmp/c.plist" && grep -q "<integer>9</integer>" "$tmp/c.plist"; then ok custom-values; else bad custom-values; fi

# a malformed plist must be rejected by the lint check
printf '<plist><dict><key>x</key></plist>' > "$tmp/bad.plist"
if plutil -lint "$tmp/bad.plist" >/dev/null 2>&1; then bad detects-malformed; else ok detects-malformed; fi

exit $fail
