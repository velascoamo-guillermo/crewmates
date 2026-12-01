# Artifact sink spike — result

**Date:** 2026-12-01
**Question:** Can the dashboard be published to a private Artifact and re-published to the *same URL* each run (update-in-place)?

## Result: PASS (mechanic), with one residual unknown

- Published a contract-compliant HTML page as a new **private** Artifact:
  `https://claude.ai/artifact/DoEx9oE8e8WyKEv7z88jYM` (v1).
- Re-published to the **same file path** → **same URL**, v2, link unchanged. Update-in-place works.
- The publish tool documents that another conversation can update the same artifact by passing its `url` — the mechanism a headless/unattended run uses.

## Residual unknown (why the local fallback stays)

The spike ran from an interactive Claude Code session that already holds the Artifact tool + claude.ai auth. It does **not** prove that an unattended `claude -p` process under launchd/cron authenticates to claude.ai and can publish. Therefore:

- The artifact sink attempts the headless publish and, on any non-zero exit, **falls back to the local HTML sink** (already built in Task 5). The scheduled run never fails to produce a page.

## Implementation note for Task 6

`render.ts` currently emits a **full standalone HTML document** (doctype/html/head/body) — correct for the local `file://` sink. The Artifact page wants **skeleton-less** content (the publish wraps it in its own doctype skeleton). Task 6 must reconcile this: give `render.ts` a mode that emits skeleton-less content (title + style + body content only) for the artifact sink, while the local sink keeps the full document. Store the artifact URL at `~/.config/projects-dashboard/artifact-url`; first run (no stored URL) creates the artifact and saves it.
