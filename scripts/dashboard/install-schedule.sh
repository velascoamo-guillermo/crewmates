#!/usr/bin/env bash
# install-schedule.sh [--dry-run] [--sink local|artifact] [--hour H] [--minute M] [--interval SECS]
# Generates ~/Library/LaunchAgents/com.guille.projects-dashboard.plist from the template
# and loads it with launchctl. --dry-run only prints the generated plist (no files, no launchctl).
# Remove: launchctl bootout gui/$(id -u)/com.guille.projects-dashboard && rm the plist.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
label="com.guille.projects-dashboard"
dry=0 sink=local hour=8 minute=0 interval=10800

usage() { echo "usage: install-schedule.sh [--dry-run] [--sink local|artifact] [--hour H] [--minute M] [--interval SECS]" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1; shift ;;
    --sink) [ $# -ge 2 ] || usage; sink="$2"; shift 2 ;;
    --hour) [ $# -ge 2 ] || usage; hour="$2"; shift 2 ;;
    --minute) [ $# -ge 2 ] || usage; minute="$2"; shift 2 ;;
    --interval) [ $# -ge 2 ] || usage; interval="$2"; shift 2 ;;
    *) usage ;;
  esac
done
case "$sink" in local|artifact) ;; *) usage ;; esac
for n in "$hour" "$minute" "$interval"; do case "$n" in ''|*[!0-9]*) usage ;; esac; done
[ "$hour" -le 23 ] && [ "$minute" -le 59 ] && [ "$interval" -ge 60 ] || usage

log_dir="${XDG_STATE_HOME:-$HOME/.local/state}/projects-dashboard"
path="$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# Exact-string substitution via awk index(): immune to & and delimiter chars in values.
# Values are XML-escaped (&, <, >) so the plist stays well-formed.
render() {
  R_REFRESH_SH="$here/refresh.sh" R_SINK="$sink" R_PATH="$path" R_HOUR="$hour" \
  R_MINUTE="$minute" R_INTERVAL="$interval" R_LOG_DIR="$log_dir" \
  awk '
    function esc(v) { gsub(/&/, "\\&amp;", v); gsub(/</, "\\&lt;", v); gsub(/>/, "\\&gt;", v); return v }
    function sub_all(line, tok, val,   out, i) {
      out = ""
      while ((i = index(line, tok)) > 0) { out = out substr(line, 1, i - 1) val; line = substr(line, i + length(tok)) }
      return out line
    }
    BEGIN {
      t["@REFRESH_SH@"] = esc(ENVIRON["R_REFRESH_SH"]); t["@SINK@"] = esc(ENVIRON["R_SINK"])
      t["@PATH@"] = esc(ENVIRON["R_PATH"]); t["@HOUR@"] = ENVIRON["R_HOUR"]
      t["@MINUTE@"] = ENVIRON["R_MINUTE"]; t["@INTERVAL@"] = ENVIRON["R_INTERVAL"]
      t["@LOG_DIR@"] = esc(ENVIRON["R_LOG_DIR"])
    }
    { for (k in t) $0 = sub_all($0, k, t[k]); print }
  ' "$here/$label.plist"
}

if [ "$dry" = 1 ]; then render; exit 0; fi

dest="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$log_dir" "$(dirname "$dest")"
render > "$dest"
plutil -lint "$dest" >/dev/null
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$dest"
echo "installed $dest (logs: $log_dir)"
