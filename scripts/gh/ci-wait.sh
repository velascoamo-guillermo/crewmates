#!/usr/bin/env bash
set -uo pipefail

# ci-wait.sh [pr-number]
#
# Blocks until every workflow run for the PR's head commit has finished.
# Without an argument, uses the PR of the current branch.
# Exit: 0 all runs green (success/skipped/neutral); 1 a run failed or was
# cancelled (run ids printed); 2 no run appeared for the commit; 3 the PR could
# not be read (rate limit, auth, network: not a CI result); 124 timeout.
#
# Only the latest run of each workflow counts, so an older failed run that a
# newer run of the same workflow replaced does not keep the result red. When
# runs end red, the PR head is read once more: if it moved (a newer push
# cancelled these runs), ci-wait follows the new head instead of reporting red.
#
# It waits on the RUN conclusion, not on the PR's checks list: a job with
# `needs:` does not exist until the job before it ends, so the checks list can
# look green while half the workflow has not started (noctiluca PR #280 merged
# red that way).
#
# One `gh run list` per poll (two API requests: runs, plus gh's workflow-name
# lookup), about 120 an hour. gh's own watchers default to 10 s (`pr checks --watch`)
# and 3 s (`run watch`); a few of them used up the account's 5000 calls/hour on
# 2026-12-08. CI here takes minutes, so the default is one poll a minute.
#
# Env: CI_WAIT_INTERVAL (60 s between polls), CI_WAIT_TIMEOUT (10800 s in
# total, so a forgotten waiter cannot run for days), CI_WAIT_NO_RUN_TIMEOUT
# (600 s for the first run to appear).

INTERVAL="${CI_WAIT_INTERVAL:-60}"
TIMEOUT="${CI_WAIT_TIMEOUT:-10800}"
NO_RUN_TIMEOUT="${CI_WAIT_NO_RUN_TIMEOUT:-600}"

pr=()
[[ -n "${1:-}" ]] && pr=("$1")
head_sha() { gh pr view ${pr[@]+"${pr[@]}"} --json headRefOid --jq .headRefOid 2>/dev/null; }
sha="$(head_sha)" && [[ -n $sha ]] || { echo "ci-wait: could not read the PR head commit" >&2; exit 3; }
echo "ci-wait: waiting for runs on $sha (poll every ${INTERVAL}s)" >&2

# One line: "none" | "pending" | "green" | "red <id> <id>..."
STATE='
  group_by(.workflowName) | map(max_by(.databaseId))
  | if length == 0 then "none"
  elif any(.[]; .status != "completed") then "pending"
  else [ .[] | select(.conclusion | IN("success", "skipped", "neutral") | not) | .databaseId ]
       | if length == 0 then "green" else "red " + (map(tostring) | join(" ")) end
    end'

start=$SECONDS
seen=$SECONDS
while :; do
  # A failed call (rate limit, network) is not a CI result: poll again.
  state="$(gh run list --commit "$sha" --limit 50 --json databaseId,status,conclusion,workflowName --jq "$STATE" 2>/dev/null)" || state="error"
  case "$state" in
    green) echo "ci-wait: all runs green on $sha"; exit 0 ;;
    red\ *)
      now="$(head_sha)" && [[ -n $now ]] || {
        echo "ci-wait: runs on $sha ended red (${state#red }) but the PR head could not be re-read; not a CI verdict" >&2; exit 3; }
      if [[ $now != "$sha" ]]; then
        echo "ci-wait: head moved from $sha to $now (runs superseded); waiting on $now" >&2
        sha=$now seen=$SECONDS
      else
        echo "ci-wait: failed runs on $sha: ${state#red }"; exit 1
      fi ;;
    none)
      if ((SECONDS - seen >= NO_RUN_TIMEOUT)); then
        echo "ci-wait: no workflow run for $sha after ${NO_RUN_TIMEOUT}s" >&2; exit 2
      fi ;;
  esac
  if ((SECONDS - start >= TIMEOUT)); then
    echo "ci-wait: timeout after ${TIMEOUT}s, last state: $state" >&2; exit 124
  fi
  sleep "$INTERVAL"
done
