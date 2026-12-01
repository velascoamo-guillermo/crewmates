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

# custom interval and hour flow through
bash "$here/install-schedule.sh" --dry-run --interval 7200 --hour 9 > "$tmp/c.plist" 2>/dev/null
if grep -q "<integer>7200</integer>" "$tmp/c.plist" && grep -q "<integer>9</integer>" "$tmp/c.plist"; then ok custom-values; else bad custom-values; fi

# a malformed plist must be rejected by the lint check
printf '<plist><dict><key>x</key></plist>' > "$tmp/bad.plist"
if plutil -lint "$tmp/bad.plist" >/dev/null 2>&1; then bad detects-malformed; else ok detects-malformed; fi

exit $fail
