#!/usr/bin/env bash
# Gather open-PR facts per repo and assign each PR a status bucket.
# Usage: dashboard-gather.sh [--config <file>] [--fixture-prs <file>] [--owner <owner>]
# Prints JSON: {generatedAt, repos:[{repo, error?, prs:[{number,title,isDraft,bucket}]}]}.
# --fixture-prs injects canned `gh pr list` JSON for a single repo (no network).
# Buckets: BLOCKER | back to impl | ready to merge | needs you | CI pending/stale
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { echo "usage: dashboard-gather.sh [--config <file>] [--fixture-prs <file>] [--owner <owner>]" >&2; exit 2; }

config="$HERE/dashboard.config.json" fixture="" owner="velascoamo-guillermo"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config) [[ $# -ge 2 ]] || usage; config="$2"; shift 2 ;;
    --fixture-prs) [[ $# -ge 2 ]] || usage; fixture="$2"; shift 2 ;;
    --owner) [[ $# -ge 2 ]] || usage; owner="$2"; shift 2 ;;
    *) usage ;;
  esac
done

# Bucket precedence: conflict or failing CI > changes requested > pending checks
# > approved (green or no CI) > everything else. Empty rollup = no CI configured,
# so such PRs are bucketed by review state only.
BUCKET_JQ='
  map(
    (.statusCheckRollup // []) as $c
    | ($c | any(
        (.conclusion as $k | ["FAILURE","CANCELLED","TIMED_OUT","ACTION_REQUIRED","STALE"] | index($k))
        or (.state as $s | ["FAILURE","ERROR"] | index($s))
      )) as $failing
    | ($c | all(
        ((.status == "COMPLETED") and (.conclusion as $k | ["SUCCESS","NEUTRAL","SKIPPED"] | index($k)))
        or (.state == "SUCCESS")
      )) as $green
    | ($c | length > 0 and ($failing | not) and ($green | not)) as $pending
    | {number, title, isDraft,
       bucket: (
         if .mergeable == "CONFLICTING" or $failing then "BLOCKER"
         elif .reviewDecision == "CHANGES_REQUESTED" then "back to impl"
         elif $pending then "CI pending/stale"
         elif .reviewDecision == "APPROVED" then "ready to merge"
         else "needs you" end)}
  )'

if [[ -n "$fixture" ]]; then
  [[ -r "$fixture" ]] || { echo "dashboard-gather: cannot read $fixture" >&2; exit 2; }
  jq -n --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson prs "$(jq "$BUCKET_JQ" "$fixture")" \
    '{generatedAt: $now, repos: [{repo: "fixture", prs: $prs}]}'
  exit 0
fi

[[ -r "$config" ]] || { echo "dashboard-gather: cannot read $config" >&2; exit 2; }
repos_json="[]"
errf="$(mktemp)"
trap 'rm -f "$errf"' EXIT
while IFS= read -r repo; do
  if raw=$(gh pr list --repo "$owner/$repo" --state open --limit 100 \
      --json number,title,isDraft,reviewDecision,mergeable,statusCheckRollup 2>"$errf"); then
    entry=$(jq -n --arg repo "$repo" --argjson prs "$(jq "$BUCKET_JQ" <<<"$raw")" '{repo: $repo, prs: $prs}')
  else
    msg=$(tr '\n' ' ' <"$errf")
    echo "dashboard-gather: $owner/$repo failed: $msg" >&2
    entry=$(jq -n --arg repo "$repo" --arg err "${msg:-gh failed}" '{repo: $repo, error: $err, prs: []}')
  fi
  repos_json=$(jq -c --argjson e "$entry" '. + [$e]' <<<"$repos_json")
done < <(jq -r '.[].repo' "$config")

jq -n --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson repos "$repos_json" '{generatedAt: $now, repos: $repos}'
