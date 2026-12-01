# Projects Status Dashboard — Design

**Date:** 2026-12-01
**Owner:** Guille (velascoamo-guillermo)
**Status:** draft for approval

## Intent & why

Guille runs many independent projects. Each morning he wants a *single* read-only
view of (a) what's pending across his GitHub projects and (b) what decisions are
waiting on his judgment — without opening four repos and four boards by hand.

This is a "lead agent as reporter": it reads and summarizes. It never merges,
codes, or moves cards. The existing controller / ticket-loop stays the thing that
*does* work; this only tells Guille where everything stands.

Explicitly **not** Claude Projects (a claude.ai chat workspace) — that's the wrong
tool. This is a scripted gather + a thin model step + a dashboard page.

## Goals

1. One dashboard, refreshed each morning, with two sections:
   - **PRs pending** — one line per open PR per repo: short title + status, flagged
     as `ready to merge` / `BLOCKER` (CI red) / `needs you` (awaiting your review) /
     `back to impl` (changes requested).
   - **Decisions for you** — anything waiting on Guille's judgment, each with 2–3
     options and the agent's preferred pick + a one-line why.
2. **Facts are gathered deterministically** by shell/`gh`/`jq` scripts. A model is
   used *only* to write the decision recommendations — never to state a PR/CI fact.
3. One stable URL (or file) Guille opens; it updates in place each run.

### Availability vs refresh cadence (DECIDED)

The **page is always available** — a persistent Artifact URL / local HTML file at a
fixed location, viewable 24/7; it never disappears between runs. "Morning" refers
only to *when the content auto-refreshes*, not to when the page exists. Refresh
happens three ways:

- a scheduled morning run (fresh state to start the day),
- a configurable recurring refresh through the day (e.g. every few hours) so the
  page isn't stale when opened,
- an **on-demand refresh** Guille can trigger any time (one command / script).

## Non-goals

- Does not merge, push, code, or move board cards.
- Does not replace the ticket-loop controller or the crewmates.
- Not cloud-scheduled (keeps private-repo auth simple — see Constraints).
- Not a general analytics/metrics tool; it's a morning triage digest.

## Anti-goals (failure even if it "works")

- **Inventing or guessing a PR / CI / review status.** Every fact on the page must
  come from a real `gh` query. A hallucinated "approved" is worse than no dashboard.
- **Leaking private repo internals to the public web.** shipyard and noctiluca are
  private and run on the Mac; the dashboard page stays private and never embeds
  anything that would expose them if the URL were shared. (See memory:
  self-hosted-runner-exposure.)

## Constraints

- Local `gh` auth: account `velascoamo-guillermo`, scopes include `repo`, `project`,
  `read:org` — covers private repos and Projects v2 boards.
- macOS; the schedule runs locally, so the Mac must be awake at run time.
- Scripts follow `crewmates/scripts/gh/` conventions: bash, `set -euo pipefail`,
  `gh` + `jq`, machine-readable stdout, errors to stderr, flag-driven.
- Initial scope: the four boarded repos under `velascoamo-guillermo` —
  shipyard (board #4), Home (#8), portfolio (#9), session-router (#10). Config is a
  list so more repos can be added later.

## Approaches considered

- **A — all-model cloud agent → live Artifact.** A cloud-scheduled agent does
  everything and publishes a page. *Dropped:* model stating facts risks
  hallucinated PR/CI status (hits the anti-goal), and cloud auth to private repos is
  extra setup.
- **B — scheduled agent → pinned GitHub issue / `DASHBOARD.md`.** *Dropped as
  primary:* lives in the source of truth and is cheapest, but plainer and no real
  layout. Kept as a possible fallback render target.
- **C — hybrid: deterministic `gh` scripts for facts + model only for the decision
  recommendations → dashboard page. CHOSEN.** Matches Guille's own "deterministic
  steps to scripts, judgment to a model" split (the ticket-loop philosophy). Facts
  can't be hallucinated; model cost is tiny (recommendations only).

## The how (decided)

1. **Config** — `dashboard.config.json` (or similar): list of `{repo, owner, board}`
   entries. Owner defaults to `velascoamo-guillermo`. Seeded with the four repos.

2. **Data layer (deterministic)** — a gather script, e.g.
   `scripts/gh/dashboard-gather.sh`, that for each configured repo emits JSON:
   - **Open PRs:** `number, title, isDraft, reviewDecision, mergeable,
     statusCheckRollup (CI state)`. Status bucket derived from those fields:
     - CI failing → `BLOCKER`
     - `CHANGES_REQUESTED` → `back to impl`
     - `APPROVED` + CI green → `ready to merge`
     - `REVIEW_REQUIRED` / awaiting → `needs you`
     - CI `PENDING` / no checks reported → `CI pending/stale` (self-hosted runner
       on the Mac may have been asleep — must never read as green/ready)
   - **Decision candidates** — inferred from existing live state (DECIDED: the
     `risk:medium`/`risk:high` labels in the ticket-loop doc are not created yet, so
     keying off them would surface nothing; only `ticket` and `blocked` exist today):
     - open issues labeled `blocked`
     - open PRs with `CHANGES_REQUESTED`
     - approved + CI-green PRs still unmerged (parked for Guille to merge)
   - No new labels required. No model involved; output is JSON on stdout.

3. **Recommendation layer (model, cheap)** — a step (Haiku, mirroring `gh-publisher`)
   that takes the decision candidates — each enriched by the gather step with its
   issue body, comments, and any linked PR/spec so options are grounded, not guessed
   from a title — and writes, per decision,
   2–3 options and a preferred pick with a one-line rationale. This is the *only*
   model step.

4. **Render** — compose facts + recommendations into HTML matching the approved
   sketch (PRs section + Decisions section), light/dark. The render step has a
   **pluggable sink** so the page bytes are produced once and the destination is the
   only thing that varies (DECIDED):
   - **Primary sink: a private Artifact**, republished to the **same URL** each run
     so it updates in place. Kept private, **never** web-published (that is the only
     thing that would expose private-repo PR titles — see anti-goals).
   - **Automatic fallback sink: a local HTML file** Guille opens via a bookmark.
     Used if the unattended republish proves unreliable; requires no redesign because
     only the sink differs.
   - **De-risk first:** before wiring the schedule, prove with a ~30-min spike that a
     headless/unattended run can re-publish to a known Artifact URL. If it can't,
     ship the local-file sink as primary.

5. **Schedule + on-demand** — a single `refresh` entrypoint runs
   gather → recommend → render. A local scheduler (launchd/cron) invokes it on a
   configurable cadence (a morning run plus a recurring daytime refresh), and Guille
   can run the same entrypoint by hand any time for an immediate refresh. Because the
   Artifact sink publishes, the run is a headless `claude` invocation holding the
   Artifact tool (and the recommendation step). Mac must be awake for a scheduled run;
   the page itself stays available regardless.

## Left to the builder

- Exact `gh` JSON field selection and the precise status-bucket mapping
  (settle against live `gh pr list --json` output; mark calls made).
- Whether the recommendation step is a dispatched Haiku subagent vs an inline cheap
  call, and the exact prompt.
- Dashboard page styling within the approved sketch (colors, spacing, icons).
- Empty-state handling (no pending PRs / no decisions).
- Config file format details.

## Calls made during the builder check (2026-12-01)

- Added a 5th PR status bucket `CI pending/stale` for sleeping self-hosted runners.
- Gather step enriches each decision candidate with issue body/comments/linked PR.
- Decision signals inferred from existing live state (no new labels) — Guille chose.
- Render sink is pluggable: private Artifact primary, local HTML fallback, proven by
  a spike first — Guille chose Artifact-primary.
