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
path="$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

render() {
  sed -e "s|@REFRESH_SH@|$here/refresh.sh|g" \
      -e "s|@SINK@|$sink|g" \
      -e "s|@PATH@|$path|g" \
      -e "s|@HOUR@|$hour|g" \
      -e "s|@MINUTE@|$minute|g" \
      -e "s|@INTERVAL@|$interval|g" \
      -e "s|@LOG_DIR@|$log_dir|g" \
      "$here/$label.plist"
}

if [ "$dry" = 1 ]; then render; exit 0; fi

dest="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$log_dir" "$(dirname "$dest")"
render > "$dest"
plutil -lint "$dest" >/dev/null
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$dest"
echo "installed $dest (logs: $log_dir)"
