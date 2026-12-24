# crewmates

Harness-agnostic agent definitions + deterministic scripts for the GitHub ticket
loop. One source of truth, thin adapters per tool (Claude Code, opencode, ...).

## Philosophy

1. **Deterministic step → script, judgment step → model.** Creating a PR when
   title/body are already decided is `gh pr create`, not an LLM call. Writing
   the PR body from a diff is judgment → cheapest capable model.
2. **The crewmate is the prompt, not the harness config.** `PROMPT.md` holds the
   role, workflow, and output contract — model-agnostic, tool-agnostic. Model
   choice and tool restrictions live in `meta.json` per harness and get baked
   into generated adapters.
3. **Delegate by context, not by org chart.** A crewmate exists because a part
   of the work needs its own fresh context (one ticket, a screenshot-heavy QA
   loop) or an independent check (review of a finished PR), not to mirror a
   team role. Delegation is the controller's call, never mandatory: a single
   script call runs inline. See
   [Unhobbling agent harnesses](https://claude.dev/blog/unhobbling-agent-harnesses/).

## Layout

```
crewmates/<name>/PROMPT.md   # role + contract, no frontmatter
crewmates/<name>/meta.json   # description + per-harness config
scripts/gh/*.sh              # deterministic gh helpers (zero tokens)
scripts/generate-adapters.ts # emits per-harness agent files
```

## Crewmates

| Name | Model tier | Role |
|---|---|---|
| `planner` | opus, read-only | Spec → file-level plan, per-task TDD strategy, dependency order |
| `implementer` | sonnet | One ticket from a brief file, strict TDD, commit + push. Never talks to gh/glab |
| `task-reviewer` | opus, read-only | Adversarial spec + quality review, file:line evidence |
| `gh-publisher` | haiku | GitHub/GitLab writing + multi-step publishing: issues, PRs/MRs (from the implementer's body draft), evidence + risk label, pre-merge check + merge. Single script calls (board moves, CI waits) run inline |
| `ui-qa` | sonnet | Argent UI verification loops; screenshots stay in its context, returns <20-line verdicts |

## Setup on a new machine

Fresh machine: the clone you run `setup.sh` from stays on `main`, always. It
is the checkout agents execute scripts from.

```bash
git clone git@github.com:velascoamo-guillermo/crewmates.git crewmates-main
cd crewmates-main && ./setup.sh
# feature work happens in a separate worktree, never in this checkout:
git worktree add -b <branch> ../crewmates origin/main
```

Existing machine whose clone sits on a feature branch: the simplest correct
fix is a separate clone that stays on `main`.

```bash
git clone git@github.com:velascoamo-guillermo/crewmates.git crewmates-main
# setup.sh never rewrites an existing CREWMATES_HOME: edit the line in ~/.zshrc
# to point at the new clone, then:
cd crewmates-main && ./setup.sh
```

(`git -C <clone> worktree add ../crewmates-main main` only works if no other
worktree has `main` checked out. A detached worktree can't `pull`, so don't
use one.)

Requires `bun` and an authenticated `gh`. The script generates adapters and adds
`CREWMATES_HOME` to `~/.zshrc` (idempotent). It writes the path of the checkout
it runs from and never rewrites an existing entry. Keep the main checkout
current, and regenerate so the installed adapters don't go stale (`doctor.sh`
reports stale adapters):

```bash
git -C "$CREWMATES_HOME" pull --ff-only && (cd "$CREWMATES_HOME" && bun run generate)
```

Health check anytime: `./doctor.sh`, run from the main worktree (it warns when
`CREWMATES_HOME` differs from the checkout it runs in) — verifies tools, auth, and
flags stale adapters (source edited without re-running `bun run generate`).
CI runs shellcheck + generator verification on every push.

## Generate adapters

```bash
bun run generate            # ~/.claude/agents + ~/.config/opencode/agent
bun run generate:dry        # preview targets
bun scripts/generate-adapters.ts --only gh-publisher
bun scripts/generate-adapters.ts --claude-out <dir> --opencode-out <dir>
```

Re-run after editing any `PROMPT.md` or `meta.json`. Generated files are build
artifacts — edit the source here, never the adapter.

## gh scripts

All assume `gh` is authenticated. Agents find them through `CREWMATES_HOME`,
which `setup.sh` writes to `~/.zshrc` when run from the main worktree (see
Setup on a new machine). The result:

```bash
# in ~/.zshrc
export CREWMATES_HOME="$HOME/Documents/Projects/crewmates-main"
```

It must point at the `main` worktree, not at a checkout where you develop:
agents run these scripts, including the merge gate, from there, so a feature
branch must never be the code they execute. Update it with
`git -C "$CREWMATES_HOME" pull --ff-only && (cd "$CREWMATES_HOME" && bun run generate)`.

| Script | Does |
|---|---|
| `next-ticket.sh [--repo o/r]` | Lowest open `ticket` issue with all `Depends on: #N` closed → `NUMBER\tTITLE` |
| `ensure-labels.sh [--repo o/r]` | Idempotently create workflow labels (`ticket`, `blocked`, `risk:low`, `risk:medium`, `risk:high`, `review:second-pass`, `spec`). Run once per repo |
| `issue-create.sh --title --body-file [--label] [--assignee @me]` | Create issue, print URL. Blockers: `--label blocked --assignee @me` |
| `pr-create.sh --title --body-file [--base] [--draft]` | Push branch (never main, never force), open PR |
| `ci-wait.sh [pr]` | Block until every workflow run on the PR head finishes (latest run per workflow; follows the head if a newer push cancels the runs), polling once a minute; exit 0 green, 1 failed/cancelled, 2 no run appeared, 3 PR unreadable, 124 timeout |
| `pr-merge.sh <pr> [--issue N] [--repo o/r] [--head <sha>]` | Squash-merge, delete branch, close issue; refuses unless the risk gate passes (see below); `--head` refuses if the PR moved past that commit |
| `risk-check.sh [--base <ref>] [--config <file>]` | From touched paths alone: prints `risk:high` plus one line per matching path and glob, or `no-escalation` |
| `evidence-publish.sh [--remote <name>] [--gif] <pr> <file>...` | Publish evidence files to the `evidence` branch, print markdown to paste into the PR |
| `board-move.sh --owner --project --repo --issue --status` | Move card on Projects v2 board |

Tests: `./scripts/gh/test-next-ticket.sh` and `./scripts/glab/test-next-ticket.sh` (dependency parsing; `Depends on:` may appear mid-line), `./scripts/gh/test-pr-merge.sh` (merge gate), `./scripts/gh/test-risk-check.sh`, `./scripts/gh/test-evidence-publish.sh`, `./scripts/gh/test-ensure-labels.sh`, `./scripts/gh/test-board-move.sh`, and `./scripts/test-prompts.sh` (prompt contracts).

## Ticket-loop hooks

Wired into `~/.claude/settings.json` by `setup.sh` via `scripts/hooks/wire.sh`:
refuses invalid JSON, validates the merged result before an atomic replace,
and writes a timestamped `settings.json.bak.<ts>` only when something changes.
Entries are keyed by script name, so moving the repo replaces them.

| Hook | Event / matcher | Does |
|---|---|---|
| `require-report.sh` | `SubagentStop` / `implementer` | Blocks the **first** stop if the last `Report: <abs path>` line is missing, relative, or points at an empty file (markdown decoration tolerated). The retry is let through (`stop_hook_active`) — one nudge, never a trap |
| `ledger-reanchor.sh` | `SessionStart` / `compact` | After compaction, injects the last 20 lines of `.superpowers/sdd/progress.md` (`CREWMATES_LEDGER_TAIL`) as data. Fails closed (silent) unless cwd is a git work tree, the ledger is ignored and untracked, no symlinks; repo git config can't execute commands |

Tests: `./scripts/ci/test-hooks.sh`.

## Risk tiers and PR evidence

Every PR carries exactly one `risk:*` label and an `## Evidence` section
(shape in `templates/pr-body.md`).

The `risk:*` label is **informational only** — it tags a PR for triage and
history, and does not change how the PR is merged. Every tier is agent-merged
the same way, once the gate passes.

| Tier | For | Evidence |
|---|---|---|
| `risk:low` | Docs, tests, internal tooling; easy to revert | `## Evidence` filled in the PR body |
| `risk:medium` | Everything else: ordinary features and bugfixes | Same |
| `risk:high` | Auth, migrations, CI, infra, secrets, signing; data loss; payments; major dependency bumps; production projects | Same |

`pr-merge.sh` enforces exactly one `risk:*` label, a filled `## Evidence`
section and green CI on the head commit (gate below). It checks CI itself
because these repos have no branch protection, so GitHub alone would merge a
red PR. Policy that agents follow but the script does not check: a reviewer
APPROVE verdict before any merge. There is no owner-merge
step and no `reviewDecision`/second-pass requirement — agents merge every tier.

**Who sets the tier.** The planner sets it per task (when unsure, higher).
The task-reviewer may raise it, never lower it. When opening a PR and again
before merging, gh-publisher takes the highest of planned tier, reviewer tier
and `risk-check.sh`, and swaps the label upward only. It never gates the merge.

**Path escalation.** `risk-check.sh` diffs `<base>...HEAD` (default
`origin/main`, else `main`) against glob patterns and says `risk:high` on any
match. Built-in globs cover migrations, `*.sql`, `.github/`, infra/k8s/terraform,
auth, secrets, `.env`, fastlane, `Podfile.lock`. A repo replaces them with
`.crewmates/risk-high-paths` (one glob per line, `#` comments); `--config`
points at another file. Exit 2 on usage errors or a bad base ref / git failure / missing `--config` file.

**The merge gate.** `pr-merge.sh` reads one `gh pr view` snapshot and refuses
(exit 3, nothing merged, no override flag) unless:

1. exactly one `risk:*` label is present, and it is low, medium or high;
2. the body has a `## Evidence` heading (outside code fences) with content and
   no unfilled `<<...>>` placeholder in it (every tier);
3. CI on the head is green: at least one check, none failed or cancelled, none
   still running (`SUCCESS`, `NEUTRAL`, `SKIPPED` count as green);
4. `--head <sha>`, if given, equals the PR's current head.

It then runs `gh pr merge --squash --delete-branch --match-head-commit <sha>`
with the head from that same snapshot, so a push after the check cannot slip
in. An unreadable PR is also exit 3; bad or missing option values are exit 2.

### Evidence storage

Binary evidence (screenshots, flow videos) lives on an orphan `evidence`
branch under `pr-<N>/`, not in the PR branch.
`evidence-publish.sh [--remote <name>] [--gif] <pr> <file>...` copies the
files there in a temporary repo, commits and pushes, then prints one markdown
line per file: images as `![name](url?raw=true)`, mp4 as a link, anything else
as a link. `?raw=true` is needed because the plain `blob/` URL is an HTML page,
which GitHub will not render inline as an image. `--gif` converts each mp4 to a
GIF under 10 MB with ffmpeg and publishes it too. It fetches the existing
branch and adds a commit (never a force-push) and works in a temp directory,
so your worktree, index and current branch are untouched. Re-running with
unchanged files pushes nothing.

## Ticket loop

1. `next-ticket.sh` picks the lowest open `ticket` whose `Depends on:` issues
   are closed; the controller writes a brief (`templates/brief.md`).
2. An `implementer` does TDD, saves evidence files, commits, pushes, and
   drafts the PR body. It never talks to GitHub.
3. `gh-publisher` opens the PR (`pr-create.sh`), publishes evidence
   (`evidence-publish.sh`), pastes it into `## Evidence`, and applies the
   risk label: the highest of the planned tier, the reviewer's `Tier:` line
   and `risk-check.sh` (which only ever raises to high). Re-checked at merge.
4. The controller runs `ci-wait.sh` in the background. On red, the excerpt goes back to an implementer.
5. `task-reviewer` reviews against spec and the Evidence section; findings
   get a fix and re-review.
6. Merge when the controller asks, once the reviewer's verdict is APPROVE and
   CI is green: `gh-publisher` merges every tier the same way via
   `pr-merge.sh`. Tier is re-checked first and only goes up; it never gates
   the merge.

## glab scripts (GitLab twins)

`scripts/glab/` mirrors `scripts/gh/` for GitLab repos: `next-ticket.sh`,
`issue-create.sh`, `mr-create.sh`, `ci-wait.sh` (REST poll, `--timeout`),
`mr-merge.sh`, `ensure-labels.sh`, and `board-move.sh` (label-driven boards:
`--issue <iid> --scope workflow --value "In Progress"` swaps scoped labels).
Agents pick the set by `git remote get-url origin`.

> Status: shellcheck/CI-verified only — not yet exercised against a real
> GitLab instance (`glab` not installed on the authoring machine). Expect to
> patch flags on first real use.

## Other scripts

| Script | Does |
|---|---|
| `quiet.sh [-C dir] [--profile p] -- <cmd...>` | Run any build/test command with the full ANSI-stripped log in a file; print only the verdict, the error/failing-test lines picked by a per-tool profile (xcodebuild, gradle, jest, bun, maestro, fastlane; auto-detected, generic tail fallback) and the log path. `--detect <cmd>` shows the profile. Keeps build noise out of agent context. Tests: `scripts/ci/test-quiet.sh` |
| `buildq.sh [--light] [--timeout s] [--label t] -- <cmd...>` / `buildq.sh status` | Machine-wide queue for build/test work on the Mac, shared by every repo, agent session and the self-hosted runner. Heavy (default: simulator/UI tests, `xcodebuild test`) runs alone; `--light` (`swift test`, builds) runs up to `BUILDQ_LIGHT_SLOTS` (2) at once, never beside a heavy job, and can't starve a waiting one. Built on macOS `/usr/bin/lockf` (flock), so a killed holder frees the queue. A waiting job checks the lock after 1, 2, 4... seconds, then every `BUILDQ_POLL` seconds (30), so a job arriving just as the queue frees can go first. Exit 75 = queue timeout (`BUILDQ_TIMEOUT`, 2700 s), nested calls run straight through. Install: `ln -s "$CREWMATES_HOME/scripts/buildq.sh" ~/.local/bin/buildq`. Tests: `scripts/ci/test-buildq.sh` |
| `fastlane-quiet.sh <dir> <lane...>` | Shim → `quiet.sh` (fastlane profile). Kept for existing callers |
| `repo-init.sh --name X [--board] [--check ci]... [--dry-run]` | Bootstrap the ticket-loop pattern: repo + labels + linked Projects v2 board + branch protection (no force push/deletion, required checks). GitHub only |
| `maestro-quiet.sh <flow.yaml> [args...]` | Shim → `quiet.sh` (maestro profile). Deterministic UI checks belong in Maestro, not in argent driving |

## Templates

`templates/` — canonical shapes for briefs, PR bodies, blocker issues, and
ADRs. gh-publisher starts from these instead of inventing structure; the
controller uses `brief.md` when writing implementer briefs.

Rule: don't wrap fastlane lanes in per-lane scripts — lanes ARE the script layer.
Logic goes in the Fastfile; scripts exist only to tame output or orchestrate
around fastlane (monorepo app→lane resolution). Document available lanes in each
project's `CLAUDE.md`.

## Skills

Personal skills no longer live here; the last state is on the `archive/skills-wip` branch.

## Adding a crewmate

1. `mkdir crewmates/<name>`, write `PROMPT.md` (role, input, workflow, output
   contract, hard rules) and `meta.json`.
2. Keep the prompt model-agnostic: explicit contracts, no reliance on the model
   inferring unstated conventions — it must work on a cheap model.
3. `bun run generate`.

Keep the roster small: a crewmate earns its place only if the role repeats with
a fixed contract, needs tool restrictions, or runs on a different model tier.
Everything else is a general-purpose agent with a good brief.
