#!/usr/bin/env bash
# buildq — one queue for heavy build/test work on this Mac, shared by every repo,
# every agent session and the self-hosted CI runner.
#
#   buildq [--light] [--timeout SEC] [--label TEXT] -- <cmd...>
#   buildq status
#
# heavy (default): simulator UI tests, full xcodebuild test. Exclusive: one at a time,
#                  and it waits for running light jobs to finish.
# --light:         swift test, plain builds. Up to BUILDQ_LIGHT_SLOTS (default 2) at
#                  once; never while a heavy job runs or waits.
#
# Locks are flock(2) locks taken with macOS /usr/bin/lockf on fds this shell holds,
# so the kernel drops them when buildq exits, even on SIGKILL. The command itself
# does not inherit the lock fds, so daemons it leaves behind can't pin the queue.
#
# Env: BUILDQ_DIR (default ~/.local/state/buildq), BUILDQ_LIGHT_SLOTS (2),
#      BUILDQ_TIMEOUT (2700 s total wait), BUILDQ_POLL (longest pause between
#      lock checks while waiting, 30 s), BUILDQ_HELD (set inside a held job;
#      a nested buildq then runs its command straight through).
# Exit: the command's own status; 75 = queue timeout (command never ran); 64 = usage.
set -uo pipefail

DIR="${BUILDQ_DIR:-$HOME/.local/state/buildq}"
SLOTS="${BUILDQ_LIGHT_SLOTS:-2}"
TIMEOUT="${BUILDQ_TIMEOUT:-2700}"
POLL="${BUILDQ_POLL:-30}"
[[ $POLL =~ ^[1-9][0-9]*$ ]] || POLL=30

usage() {
  sed -n '4,5p' "$0" | sed 's/^# *//' >&2
  exit 64
}

# list <subdir>: one line per live entry; prunes entries whose process is gone
list() {
  local f pid weight label start cmd
  for f in "$DIR/$1"/*; do
    [[ -f $f ]] || continue
    pid="${f##*/}"
    if ! kill -0 "$pid" 2>/dev/null; then rm -f "$f"; continue; fi
    IFS='|' read -r weight label start cmd <"$f"
    printf '%-6s %-28s %4sm  pid %-6s %s\n' "$weight" "$label" "$((($(date +%s) - start) / 60))" "$pid" "$cmd"
  done
}

holders_brief() { # "label (weight, Nm)" for each holder, comma-separated
  list holders | awk '{printf "%s%s (%s, %s)", (NR>1?", ":""), $2, $1, $3}'
}

status() {
  local h w
  h="$(list holders)"; w="$(list waiting)"
  if [[ -z $h && -z $w ]]; then echo "buildq: idle"; return 0; fi
  [[ -n $h ]] && { echo "running:"; echo "$h"; }
  [[ -n $w ]] && { echo "waiting:"; echo "$w"; }
  return 0
}

# --- args
[[ ${1:-} == status ]] && { status; exit 0; }
weight=heavy
label=""
while (($#)); do
  case "$1" in
    --light) weight=light; shift ;;
    --timeout) [[ ${2:-} =~ ^[0-9]+$ ]] || usage; TIMEOUT="$2"; shift 2 ;;
    --label) [[ -n ${2:-} ]] || usage; label="$2"; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
(($#)) || usage

# Nested call inside a job that already holds the queue: just run it.
[[ -n ${BUILDQ_HELD:-} ]] && exec "$@"

if [[ -z $label ]]; then
  if [[ -n ${GITHUB_REPOSITORY:-} ]]; then label="ci:${GITHUB_REPOSITORY##*/}#${GITHUB_RUN_ID:-?}"
  else label="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"; fi
fi

mkdir -p "$DIR/holders" "$DIR/waiting"
record() { printf '%s|%s|%s|%s\n' "$weight" "$label" "$(date +%s)" "$*" >"$DIR/$1/$$"; }
trap 'rm -f "$DIR/holders/$$" "$DIR/waiting/$$"' EXIT

deadline=$((SECONDS + TIMEOUT))
waited=0

timeout_out() {
  echo "buildq: queue timeout after ${TIMEOUT}s waiting for the $weight lock; held by: $(holders_brief). Command not run." >&2
  exit 75
}

# take <fd> [wait]: lock fd; with "wait", block until the deadline (announcing who we wait for)
take() {
  lockf -s -t 0 "$1" 2>/dev/null && return 0
  [[ ${2:-} == wait ]] || return 1
  if ((!waited)); then
    waited=$SECONDS
    record waiting "$cmd_str"
    echo "buildq: waiting for the $weight lock; held by: $(holders_brief)" >&2
  fi
  # Not `lockf -t <left>`: on an fd it retries without pause and burns a whole core.
  # sleep must not inherit the gate, or it would outlive a killed buildq holding it.
  # Pauses grow 1, 2, 4... up to POLL: a light job holds the gate only for a moment.
  local left nap=1
  while ((left = deadline - SECONDS, left > 0)); do
    ((nap = nap < POLL ? nap : POLL))
    sleep "$((left < nap ? left : nap))" 8>&-
    lockf -s -t 0 "$1" 2>/dev/null && return 0
    ((nap *= 2))
  done
  timeout_out
}

cmd_str="$*"
gate=8
exec 8>>"$DIR/gate.lock"
take "$gate" wait
slot_fds=()
if [[ $weight == heavy ]]; then
  # Keep the gate for the whole run: new light jobs queue behind us.
  for ((i = 1; i <= SLOTS; i++)); do
    fd=$((20 + i)); eval "exec $fd>>\"\$DIR/light-$i.lock\""; take "$fd" wait; slot_fds+=("$fd")
  done
else
  while :; do
    for ((i = 1; i <= SLOTS; i++)); do
      fd=$((20 + i)); eval "exec $fd>>\"\$DIR/light-$i.lock\""
      if take "$fd"; then slot_fds+=("$fd"); break 2; fi
      eval "exec $fd>&-"
    done
    if ((!waited)); then
      waited=$SECONDS; record waiting "$cmd_str"
      echo "buildq: waiting for a light slot; held by: $(holders_brief)" >&2
    fi
    ((SECONDS < deadline)) || timeout_out
    sleep 1
  done
  exec 8>&-   # light jobs only pass through the gate
fi

rm -f "$DIR/waiting/$$"
((waited)) && echo "buildq: got the $weight lock after $((SECONDS - waited))s" >&2
record holders "$cmd_str"

# Run the command without the lock fds, so anything it leaves running can't hold the queue.
close=()
[[ $weight == heavy ]] && close+=("$gate")
close+=(${slot_fds[@]+"${slot_fds[@]}"})
redir=""
for fd in ${close[@]+"${close[@]}"}; do redir+=" $fd>&-"; done
export BUILDQ_HELD=1
eval '"$@"'"$redir"
