#!/usr/bin/env bash
set -uo pipefail

# test-buildq.sh — behaviour tests for scripts/buildq.sh.
# Each test gets its own BUILDQ_DIR so nothing touches the real machine queue.
# Jobs log "start <id>" / "end <id>" lines; overlap checks read that log.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BQ="$ROOT/scripts/buildq.sh"
export BUILDQ_POLL=1   # the 30 s default would make every waiting test slow
fail=0
TMP="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$TMP"' EXIT

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1: $2"; fail=1; }

fresh() { # fresh <name>: new queue dir + event log, exported for jobs
  export BUILDQ_DIR="$TMP/$1/q"; LOG="$TMP/$1/log"; mkdir -p "$BUILDQ_DIR"; : >"$LOG"
}
job() { # job <id> <secs>: a command that records its own run window
  echo "bash -c 'echo start $1 >>$LOG; sleep $2; echo end $1 >>$LOG'"
}
# max_parallel: highest number of jobs running at the same time, from LOG
max_parallel() {
  awk '/^start/{n++; if(n>m)m=n} /^end/{n--} END{print m+0}' "$LOG"
}
wait_for() { # wait_for <file> <pattern>: up to 10 s
  local i; for ((i = 0; i < 100; i++)); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1
}

# 1. exit code and output pass through
fresh passthrough
out=$("$BQ" -- bash -c 'echo hello; exit 3' 2>/dev/null); code=$?
[[ $code == 3 && $out == hello ]] && ok "passes output and exit code through" || bad passthrough "exit=$code out=$out"

# 2. a command's own exit 75 is not mistaken for a queue timeout
fresh exit75
err=$("$BQ" -- bash -c 'exit 75' 2>&1 >/dev/null); code=$?
[[ $code == 75 && $err != *"queue timeout"* ]] && ok "command exit 75 is not a queue timeout" || bad exit75 "exit=$code err=$err"

# 3. heavy jobs never overlap
fresh heavy
eval "\"$BQ\" -- $(job a 1)" & eval "\"$BQ\" -- $(job b 1)" & eval "\"$BQ\" -- $(job c 1)" & wait
[[ $(max_parallel) == 1 && $(grep -c end "$LOG") == 3 ]] && ok "heavy jobs run one at a time" || bad heavy "max=$(max_parallel) log=$(tr '\n' ' ' <"$LOG")"

# 4. light jobs share BUILDQ_LIGHT_SLOTS slots (2): at most 2 at once, and they do overlap
fresh light
export BUILDQ_LIGHT_SLOTS=2
for id in a b c d; do eval "\"$BQ\" --light -- $(job $id 4)" & done; wait   # longer than a pause at the gate
unset BUILDQ_LIGHT_SLOTS
[[ $(max_parallel) == 2 && $(grep -c end "$LOG") == 4 ]] && ok "light jobs run 2 at a time" || bad light "max=$(max_parallel) log=$(tr '\n' ' ' <"$LOG")"

# 5. a light job waits while a heavy job runs
fresh mixed
eval "\"$BQ\" -- $(job heavy 2)" & wait_for "$LOG" "start heavy"
eval "\"$BQ\" --light -- $(job light 0)" & wait
[[ $(tr '\n' ' ' <"$LOG") == "start heavy end heavy start light end light " ]] && ok "light waits for heavy" || bad mixed "log=$(tr '\n' ' ' <"$LOG")"

# 6. a heavy job waits for running light jobs to finish
fresh drain
eval "\"$BQ\" --light -- $(job light 2)" & wait_for "$LOG" "start light"
eval "\"$BQ\" -- $(job heavy 0)" & wait
[[ $(tr '\n' ' ' <"$LOG") == "start light end light start heavy end heavy " ]] && ok "heavy waits for light jobs" || bad drain "log=$(tr '\n' ' ' <"$LOG")"

# 6b. a waiting heavy job is not starved: a light job arriving after it runs after it
fresh starve
eval "\"$BQ\" --light -- $(job light1 2)" & wait_for "$LOG" "start light1"
eval "\"$BQ\" -- $(job heavy 0)" &
for ((i = 0; i < 50; i++)); do [[ -n $(ls "$BUILDQ_DIR/waiting" 2>/dev/null) ]] && break; sleep 0.1; done
eval "\"$BQ\" --light -- $(job light2 0)" & wait
[[ $(tr '\n' ' ' <"$LOG") == "start light1 end light1 start heavy end heavy start light2 end light2 " ]] && ok "waiting heavy is not starved by new light jobs" || bad starve "log=$(tr '\n' ' ' <"$LOG")"

# 7. timeout: exit 75, clear message naming the holder, command never runs
fresh timeout
eval "\"$BQ\" --label holder-job -- $(job holder 3)" & wait_for "$LOG" "start holder"
err=$("$BQ" --timeout 1 -- bash -c "echo start late >>$LOG" 2>&1); code=$?
wait
if [[ $code == 75 && $err == *"queue timeout"* && $err == *"holder-job"* ]] && ! grep -q late "$LOG"; then ok "timeout exits 75 and names the holder"
else bad timeout "exit=$code err=$err log=$(tr '\n' ' ' <"$LOG")"; fi

# 8. nested buildq inside a held job runs straight through (no self-deadlock)
fresh nested
( sleep 10; pkill -f "buildq.sh -- .*buildq.sh -- echo inner" ) & guard=$!
out=$("$BQ" -- "$BQ" -- echo inner 2>/dev/null); code=$?
kill "$guard" 2>/dev/null
[[ $code == 0 && $out == inner ]] && ok "nested buildq does not deadlock" || bad nested "exit=$code out=$out"

# 9. status shows the holder's label and command while it runs
fresh status
eval "\"$BQ\" --label noctiluca-ui -- $(job s 2)" & wait_for "$LOG" "start s"
st=$("$BQ" status)
wait
after=$("$BQ" status)
if [[ $st == *noctiluca-ui* && $st == *"sleep 2"* && $after != *noctiluca-ui* ]]; then ok "status lists the running holder, then clears"
else bad status "during=[$st] after=[$after]"; fi

# 10. a SIGKILLed holder releases the queue
fresh killed
"$BQ" -- bash -c "echo start victim >>$LOG; sleep 30" & victim=$!
wait_for "$LOG" "start victim"
pkill -9 -P "$victim" 2>/dev/null; kill -9 "$victim" 2>/dev/null
out=$("$BQ" --timeout 5 -- echo next 2>/dev/null); code=$?
[[ $code == 0 && $out == next ]] && ok "killed holder releases the queue" || bad killed "exit=$code out=$out"

# 11. waiting job prints who it is waiting for
fresh waitmsg
eval "\"$BQ\" --label first-job -- $(job first 2)" & wait_for "$LOG" "start first"
err=$("$BQ" -- true 2>&1 >/dev/null)
wait
[[ $err == *"waiting"*"first-job"* ]] && ok "waiting message names the holder" || bad waitmsg "err=$err"

# 12. usage errors
fresh usage
"$BQ" >/dev/null 2>&1; c1=$?
"$BQ" --bogus -- true >/dev/null 2>&1; c2=$?
[[ $c1 == 64 && $c2 == 64 ]] && ok "usage errors exit 64" || bad usage "noargs=$c1 bogus=$c2"

# 13. waiting is idle: the waiter sleeps between lock checks instead of spinning on a core
fresh idle
eval "\"$BQ\" -- $(job holder 5)" & wait_for "$LOG" "start holder"
/usr/bin/time -p -o "$TMP/idle/time" "$BQ" -- true 2>/dev/null
wait
read -r real cpu < <(LC_ALL=C awk '/^real/{r=$2} /^(user|sys)/{t+=$2} END{printf "%d %d\n", r*1000, t*1000}' "$TMP/idle/time")
((real > 2000 && cpu < 1000)) && ok "a waiting job is idle ($cpu ms CPU in $real ms)" || bad idle "used $cpu ms CPU in $real ms"

[[ $fail == 0 ]] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
