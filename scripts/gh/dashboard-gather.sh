#!/usr/bin/env bash
# Gather open-PR facts per repo, assign each PR a status bucket, and collect
# decision candidates (things waiting on a human call) with context.
# Usage: dashboard-gather.sh [--config <file>] [--fixture-prs <file>]
#          [--fixture-decisions <file>] [--owner <owner>]
# Prints JSON: {generatedAt, repos:[{repo, error?, prs:[{number,title,isDraft,bucket}]}],
#   decisions:[{kind,repo,ref,title,context}]}.
# decision kind: blocked-issue | changes-requested | awaiting-merge (approved + CI green).
# --fixture-prs injects canned `gh pr list` JSON for a single repo (no network).
# --fixture-decisions injects {issues:[...], prs:[...]} for decision candidates.
# Buckets: BLOCKER | back to impl | ready to merge | needs you | CI pending/stale
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { echo "usage: dashboard-gather.sh [--config <file>] [--fixture-prs <file>] [--fixture-decisions <file>] [--owner <owner>]" >&2; exit 2; }

config="$HERE/dashboard.config.json" fixture="" dfixture="" owner="velascoamo-guillermo"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config) [[ $# -ge 2 ]] || usage; config="$2"; shift 2 ;;
    --fixture-prs) [[ $# -ge 2 ]] || usage; fixture="$2"; shift 2 ;;
    --fixture-decisions) [[ $# -ge 2 ]] || usage; dfixture="$2"; shift 2 ;;
    --owner) [[ $# -ge 2 ]] || usage; owner="$2"; shift 2 ;;
    *) usage ;;
  esac
done

# Bucket precedence: conflict or failing CI > changes requested > pending checks
# > approved (green or no CI) > everything else. Empty rollup = no CI configured,
# so such PRs are bucketed by review state only.
BUCKET_DEF='
  def bucket:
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
    | if .mergeable == "CONFLICTING" or $failing then "BLOCKER"
      elif .reviewDecision == "CHANGES_REQUESTED" then "back to impl"
      elif $pending then "CI pending/stale"
      elif .reviewDecision == "APPROVED" then "ready to merge"
      else "needs you" end;'
BUCKET_JQ="$BUCKET_DEF"'
  map({number, title, isDraft, bucket: bucket})'

# Decision candidates. Input: {repo, issues, prs}. Context = body + comment text
# + any #N refs found in the body (never empty: falls back to the title).
# awaiting-merge reuses the bucket logic: approved, green/no CI, no conflict.
DECISIONS_JQ="$BUCKET_DEF"'
  def ctx:
    ([.body // "", ((.comments // [])[] | .body // "")] | map(select(length > 0)))
    + (([(.body // "") | scan("#[0-9]+")] | unique) as $r
       | if ($r | length) > 0 then ["Linked: " + ($r | join(", "))] else [] end)
    | if length == 0 then [.title] else . end
    | join("\n\n");
  . as $in
  | [ ($in.issues // [])[]
      | {kind: "blocked-issue", repo: $in.repo, ref: .number, title, context: ctx} ]
  + [ ($in.prs // [])[]
      | select(.reviewDecision == "CHANGES_REQUESTED")
      | {kind: "changes-requested", repo: $in.repo, ref: .number, title, context: ctx} ]
  + [ ($in.prs // [])[]
      | select(.reviewDecision == "APPROVED" and bucket == "ready to merge")
      | {kind: "awaiting-merge", repo: $in.repo, ref: .number, title, context: ctx} ]'

if [[ -n "$fixture" || -n "$dfixture" ]]; then
  repos='[]' decisions='[]'
  if [[ -n "$fixture" ]]; then
    [[ -r "$fixture" ]] || { echo "dashboard-gather: cannot read $fixture" >&2; exit 2; }
    repos=$(jq -c "[{repo: \"fixture\", prs: ($BUCKET_JQ)}]" "$fixture")
  fi
  if [[ -n "$dfixture" ]]; then
    [[ -r "$dfixture" ]] || { echo "dashboard-gather: cannot read $dfixture" >&2; exit 2; }
    decisions=$(jq -c ".repo = \"fixture\" | $DECISIONS_JQ" "$dfixture")
  fi
  jq -n --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson repos "$repos" --argjson decisions "$decisions" \
    '{generatedAt: $now, repos: $repos, decisions: $decisions}'
  exit 0
fi

[[ -r "$config" ]] || { echo "dashboard-gather: cannot read $config" >&2; exit 2; }
work="$(mktemp -d)"
errf="$work/err"
trap 'rm -rf "$work"' EXIT
: >"$work/repos.ndjson"; : >"$work/decisions.ndjson"
# Payloads (bodies + comments for up to 100 PRs) go through temp files, never argv.
while IFS= read -r repo; do
  prsf="$work/prs.json" issf="$work/issues.json"
  derr=""
  if gh pr list --repo "$owner/$repo" --state open --limit 100 \
      --json number,title,isDraft,reviewDecision,mergeable,statusCheckRollup,body,comments >"$prsf" 2>"$errf" \
    && entry=$(jq -c --arg repo "$repo" "{repo: \$repo, prs: ($BUCKET_JQ)}" "$prsf" 2>"$errf"); then
    # Issue and PR decisions are isolated: a failing query drops only its own
    # half and is reported on the repo entry as decisionsError.
    if ! gh issue list --repo "$owner/$repo" --label blocked --state open --limit 100 \
        --json number,title,body,comments >"$issf" 2>"$errf"; then
      derr="issue list failed: $(tr '\n' ' ' <"$errf")"
      echo "dashboard-gather: $owner/$repo $derr" >&2
      echo '[]' >"$issf"
    fi
    if ! jq -nc --arg repo "$repo" --slurpfile i "$issf" --slurpfile p "$prsf" \
        "{repo: \$repo, issues: \$i[0], prs: \$p[0]} | $DECISIONS_JQ" >>"$work/decisions.ndjson" 2>"$errf"; then
      derr="${derr:+$derr; }decision build failed: $(tr '\n' ' ' <"$errf")"
      echo "dashboard-gather: $owner/$repo $derr" >&2
    fi
    [[ -z "$derr" ]] || entry=$(jq -c --arg e "$derr" '. + {decisionsError: $e}' <<<"$entry")
  else
    msg=$(tr '\n' ' ' <"$errf")
    echo "dashboard-gather: $owner/$repo failed: $msg" >&2
    entry=$(jq -nc --arg repo "$repo" --arg err "${msg:-gh failed}" '{repo: $repo, error: $err, prs: []}')
  fi
  echo "$entry" >>"$work/repos.ndjson"
done < <(jq -r '.[].repo' "$config")

jq -n --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --slurpfile repos "$work/repos.ndjson" --slurpfile d "$work/decisions.ndjson" \
  '{generatedAt: $now, repos: $repos, decisions: ($d | add // [])}'
