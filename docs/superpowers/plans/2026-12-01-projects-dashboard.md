# Projects Status Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A read-only, always-available dashboard that shows pending PRs and decisions-waiting-on-Guille across his four boarded GitHub repos, refreshed on a schedule and on demand.

**Architecture:** Deterministic bash + `gh`/`jq` gather all facts into `data.json` (no model, so no hallucinated statuses). A cheap headless `claude --model haiku` step turns decision candidates into `recommendations.json`. A Bun/TS renderer composes both into one HTML page. A pluggable sink writes that HTML to a local file (primary-safe) or publishes it to a private Artifact (via a headless `claude` session holding the Artifact tool). A single `refresh` entrypoint runs the chain; launchd schedules it and Guille can run it by hand.

**Tech Stack:** bash + `gh` + `jq` (gather), Bun + TypeScript (render, `bun test`), headless `claude -p` (recommendations + Artifact sink), launchd (schedule).

**Spec:** `docs/superpowers/specs/2026-12-01-projects-dashboard-design.md`

## Global Constraints

- Facts (PR number/title/status, decision candidates) come **only** from real `gh` queries — a model never states a fact. Copied verbatim from spec anti-goals.
- Repos (owner `velascoamo-guillermo`): shipyard (board 4), Home (8), portfolio (9), session-router (10). Config is a list; more can be added.
- Scripts follow `scripts/gh/` conventions: `set -euo pipefail`, machine-readable stdout, errors to stderr, flag-driven.
- Decision signals inferred from **existing** live state only — no new labels (`risk:*` labels do not exist; only `ticket`, `blocked`).
- PR status buckets: `BLOCKER` (CI failing), `back to impl` (CHANGES_REQUESTED), `ready to merge` (APPROVED + CI green), `needs you` (review required/awaiting), `CI pending/stale` (checks PENDING / none reported — self-hosted runner may be asleep; never read as green).
- Artifact sink: private, **never** web-published.
- Guille's defaults: Bun over Node; strict TypeScript, explicit types on public boundaries.

## Review Focus

- **Repo/board unreachable** (`gh` error, rate limit, network): one repo failing must not abort the whole dashboard — that repo renders a visible "data unavailable" note, others still show. (Task 1 + Task 5)
- **PR with no checks and no review decision** (like shipyard #33: `reviewDecision:""`, `statusCheckRollup:[]`): must bucket as `needs you` / `CI pending/stale`, never `ready to merge`. (Task 1)
- **Recommendation model unavailable/times out:** render decisions **without** recommendations rather than failing the page. (Task 4 + Task 3)
- **Empty state** (no pending PRs and/or no decisions): render a clean "all clear" section, not a broken/empty block. (Task 3)
- **Stale CI on self-hosted repos** (Mac was asleep → PENDING): surfaces as `CI pending/stale`, distinct from green. (Task 1)

---

### Task 1: Gather — PR facts and status buckets

**Files:**
- Create: `scripts/gh/dashboard.config.json` (array of `{repo, board}`; owner defaults to `velascoamo-guillermo`)
- Create: `scripts/gh/dashboard-gather.sh`
- Test: `scripts/gh/test-dashboard-gather.sh`
- Create: `scripts/gh/fixtures/prs-mixed.json` (saved `gh pr list --json` sample covering each bucket incl. the empty-review/no-checks case)

**Interfaces:**
- Produces: `dashboard-gather.sh [--config PATH] [--fixture-prs PATH]` prints JSON to stdout: `{ generatedAt, repos: [{ repo, error?, prs: [{ number, title, isDraft, bucket }] }] }`. `--fixture-prs` injects canned `gh pr list` JSON (one repo) so tests avoid network. `bucket` ∈ the five Global-Constraint values.

- [ ] **Step 1: Write the failing test.** In `test-dashboard-gather.sh`, run the script with `--fixture-prs fixtures/prs-mixed.json` and assert, via `jq`, one PR maps to each bucket, and the empty-`reviewDecision`/empty-`statusCheckRollup` PR maps to `needs you` (not `ready to merge`).
- [ ] **Step 2: Run it; verify it fails** (`dashboard-gather.sh: not found` / wrong buckets). Run: `bash scripts/gh/test-dashboard-gather.sh`. Expected: FAIL.
- [ ] **Step 3: Implement `dashboard-gather.sh`.** Read config; for each repo call `gh pr list --json number,title,isDraft,reviewDecision,mergeable,statusCheckRollup`; derive `bucket` with a `jq` mapping (CI state from `statusCheckRollup` conclusion/status; empty rollup → `CI pending/stale` only if checks exist and are pending, else treat no-checks PR by review state). In fixture mode, read the file instead of calling `gh`. Emit the Produces shape.
- [ ] **Step 4: Run tests; verify pass.** Run: `bash scripts/gh/test-dashboard-gather.sh`. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(dashboard): gather PR facts with status buckets`

---

### Task 2: Gather — decision candidates with context

**Files:**
- Modify: `scripts/gh/dashboard-gather.sh`
- Modify: `scripts/gh/test-dashboard-gather.sh`
- Create: `scripts/gh/fixtures/decisions.json` (blocked issues + CHANGES_REQUESTED PRs + approved/green unmerged PRs, with bodies/comments)

**Interfaces:**
- Produces: adds `decisions: [{ kind, repo, ref, title, context }]` to the gather output. `kind` ∈ `blocked-issue | changes-requested | awaiting-merge`. `context` = issue/PR body + comment text + linked PR ref, concatenated, for the recommender. Driven by `--fixture-decisions PATH` in tests.

- [ ] **Step 1: Write the failing test.** Assert the three `kind`s each appear once from the fixture, and each decision carries non-empty `context`.
- [ ] **Step 2: Run; verify fail.** Run: `bash scripts/gh/test-dashboard-gather.sh`. Expected: FAIL (`decisions` absent).
- [ ] **Step 3: Implement.** Add queries: `gh issue list --label blocked --state open`; PRs with `reviewDecision==CHANGES_REQUESTED`; PRs with `reviewDecision==APPROVED` + CI green + open. Enrich each with body + comments (`--json body,comments` / `gh pr view`) and any `#N` linked ref found in the body. Fixture mode reads the file.
- [ ] **Step 4: Run tests; verify pass.**
- [ ] **Step 5: Commit.** `feat(dashboard): gather decision candidates with context`

---

### Task 3: Render — HTML page from data + recommendations

**Files:**
- Create: `scripts/dashboard/render.ts`
- Create: `scripts/dashboard/render.test.ts`
- Create: `scripts/dashboard/package.json` (Bun; `"type":"module"`)

**Interfaces:**
- Consumes: `data.json` (Task 1+2 shape), optional `recommendations.json` (Task 4 shape).
- Produces: `renderDashboard(data: DashboardData, recs: Recommendations | null): string` returning a full HTML document (two sections matching the spec sketch; light/dark via CSS). Exported for tests; also runnable as `bun render.ts <data.json> [recs.json] > out.html`.

- [ ] **Step 1: Write failing tests** (`bun test`): (a) a `ready to merge` PR row shows its number/title and the ready flag; (b) a decision with recs shows 2–3 options and the preferred pick marked; (c) `recs = null` still renders the decision (title + context summary), no throw; (d) empty data renders an "all clear" state.
- [ ] **Step 2: Run; verify fail.** Run: `cd scripts/dashboard && bun test`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement `renderDashboard`** with explicit TS types for `DashboardData`/`Recommendations`; template the two sections; mark the preferred option; handle null recs and empty arrays.
- [ ] **Step 4: Run tests; verify pass.** Run: `cd scripts/dashboard && bun test`. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(dashboard): HTML renderer with empty/no-recs handling`

---

### Task 4: Recommendations — cheap headless model step

**Files:**
- Create: `scripts/dashboard/recommend.sh`
- Create: `scripts/dashboard/recommend.schema.json` (JSON Schema for the output)
- Create: `scripts/dashboard/test-recommend.sh`

**Interfaces:**
- Produces: `recommend.sh <data.json>` prints `recommendations.json`: `{ byRef: { "<repo>#<ref>": { options: [string,2..3], preferred: number, why: string } } }`. On model failure/timeout it prints `{ "byRef": {} }` and exits 0 (graceful empty — render degrades per Task 3).

- [ ] **Step 1: Write failing test.** With a stubbed `CLAUDE_BIN` pointing at a fake that (a) returns valid JSON → assert it validates against the schema and is passed through; (b) exits non-zero → assert output is `{"byRef":{}}` and exit 0.
- [ ] **Step 2: Run; verify fail.** Run: `bash scripts/dashboard/test-recommend.sh`. Expected: FAIL.
- [ ] **Step 3: Implement.** Extract `decisions` from data.json; call `"${CLAUDE_BIN:-claude}" -p --model claude-haiku-5-5` with a prompt that, per decision, emits 2–3 options + preferred index + one-line why, grounded in `context`; validate against schema (`jq`-based check); on any failure emit empty. No facts invented — options are about the decision, not PR/CI state.
- [ ] **Step 4: Run tests; verify pass.**
- [ ] **Step 5: Commit.** `feat(dashboard): haiku recommendation step with graceful fallback`

---

### Task 5: Refresh entrypoint + local sink (always-available local HTML)

**Files:**
- Create: `scripts/dashboard/refresh.sh`
- Create: `scripts/dashboard/test-refresh.sh`

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces: `refresh.sh [--config PATH] [--sink local|artifact] [--out PATH]`. Default `--sink local`, `--out ~/.local/share/projects-dashboard/index.html`. Runs gather → recommend → render → sink. A repo that errored in gather still renders (its note shows); a failed recommend still renders. Exit 0 on a produced page.

- [ ] **Step 1: Write failing test.** End-to-end with fixtures + stubbed `CLAUDE_BIN`: assert `--sink local --out <tmp>` writes an HTML file containing both section headers and a known PR number; assert a gather repo-error fixture still yields a page with the "data unavailable" note.
- [ ] **Step 2: Run; verify fail.** Run: `bash scripts/dashboard/test-refresh.sh`. Expected: FAIL.
- [ ] **Step 3: Implement** the pipeline wiring + local sink (atomic write to `--out`, `mkdir -p` its dir). `artifact` sink is a stub that errors "not yet wired" here (Task 6 fills it).
- [ ] **Step 4: Run tests; verify pass.**
- [ ] **Step 5: Commit.** `feat(dashboard): refresh entrypoint with local sink`

---

### Task 6: Artifact sink (prove the unattended publish, then wire it)

**Files:**
- Create: `scripts/dashboard/artifact-sink.sh`
- Modify: `scripts/dashboard/refresh.sh`
- Create: `docs/superpowers/specs/dashboard-artifact-spike.md` (records the spike result + Artifact URL)

**Interfaces:**
- Consumes: rendered HTML path + a stored Artifact URL (`~/.config/projects-dashboard/artifact-url`).
- Produces: `artifact-sink.sh <html-path>` publishes/updates the HTML to the stored private Artifact URL via a headless `claude -p` session that holds the Artifact tool (read-then-republish same URL). First run (no stored URL) creates the Artifact and saves its URL.

- [ ] **Step 1: Spike (manual, before coding the sink).** Run one headless `claude -p` that publishes a tiny HTML page to a new private Artifact, then a second run that re-publishes to the **same URL**. Record in the spike doc whether unattended read+republish works. If it does **not**, stop: keep `--sink local` as primary, mark the Artifact sink deferred, and note it. Expected recorded result: PASS or documented failure.
- [ ] **Step 2 (only if spike passed): Write failing test.** Stub `CLAUDE_BIN`; assert `artifact-sink.sh` passes the HTML path and stored URL to the publish invocation, and that a missing URL triggers the create-and-store path.
- [ ] **Step 3: Run; verify fail.**
- [ ] **Step 4: Implement** `artifact-sink.sh`; wire `--sink artifact` in `refresh.sh` to call it and fall back to local sink (with a stderr warning) if it exits non-zero.
- [ ] **Step 5: Run tests; verify pass.**
- [ ] **Step 6: Commit.** `feat(dashboard): private Artifact sink with local fallback`

---

### Task 7: Schedule (launchd) + on-demand

**Files:**
- Create: `scripts/dashboard/com.guille.projects-dashboard.plist` (template)
- Create: `scripts/dashboard/install-schedule.sh`
- Create: `scripts/dashboard/README.md`

**Interfaces:**
- Produces: `install-schedule.sh` loads a launchd agent running `refresh.sh` on a configurable cadence (a morning run + a recurring daytime interval). README documents on-demand use (`refresh.sh` by hand), the config file, and the chosen sink.

- [ ] **Step 1: Write failing test.** `scripts/dashboard/test-plist.sh` asserts the generated plist is valid (`plutil -lint`) and references `refresh.sh` with the configured interval.
- [ ] **Step 2: Run; verify fail.**
- [ ] **Step 3: Implement** the plist template + `install-schedule.sh` (generates plist from config, `launchctl bootstrap`); write the README.
- [ ] **Step 4: Run test; verify pass.** Run: `bash scripts/dashboard/test-plist.sh`. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(dashboard): launchd schedule, on-demand refresh, docs`
