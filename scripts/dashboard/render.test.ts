import { describe, expect, test } from "bun:test";
import { renderDashboard, type DashboardData, type Recommendations } from "./render";

const base: DashboardData = { generatedAt: "2026-12-01T10:00:00Z", repos: [], decisions: [] };

describe("renderDashboard", () => {
  test("(a) ready-to-merge PR row shows number, title and flag", () => {
    const html = renderDashboard(
      { ...base, repos: [{ repo: "acme/app", prs: [{ number: 42, title: "Add widget", isDraft: false, bucket: "ready to merge" }] }] },
      null,
    );
    expect(html).toContain("acme/app");
    expect(html).toContain("#42");
    expect(html).toContain("Add widget");
    expect(html).toContain('data-bucket="ready to merge"');
  });

  test("(b) decision with recs shows options and marks preferred", () => {
    const data: DashboardData = {
      ...base,
      decisions: [{ kind: "blocked-issue", repo: "acme/app", ref: 7, title: "Pick DB", context: "needs call" }],
    };
    const recs: Recommendations = { byRef: { "acme/app#7": { options: ["Postgres", "SQLite"], preferred: 1, why: "simpler ops" } } };
    const html = renderDashboard(data, recs);
    expect(html).toContain("Postgres");
    expect(html).toContain("SQLite");
    expect(html).toContain("simpler ops");
    expect(html).toMatch(/<li class="option preferred"[^>]*>\s*SQLite/);
    expect(html).not.toMatch(/<li class="option preferred"[^>]*>\s*Postgres/);
  });

  test("(c) null recs still renders the decision", () => {
    const html = renderDashboard(
      { ...base, decisions: [{ kind: "awaiting-merge", repo: "acme/app", ref: 9, title: "Ship <it> & go", context: "waiting 3d" }] },
      null,
    );
    expect(html).toContain("Ship &lt;it&gt; &amp; go");
    expect(html).toContain("waiting 3d");
  });

  test("(d) empty data renders all clear", () => {
    const html = renderDashboard(base, null);
    expect(html.toLowerCase()).toContain("all clear");
  });

  test("(e) repo error renders data unavailable note", () => {
    const html = renderDashboard({ ...base, repos: [{ repo: "acme/bad", error: "gh failed", prs: [] }] }, null);
    expect(html.toLowerCase()).toContain("data unavailable");
    expect(html).toContain("gh failed");
  });

  test("(f) fragment mode has title/style/content but no document skeleton; default keeps it", () => {
    const data: DashboardData = {
      ...base,
      repos: [{ repo: "acme/app", prs: [{ number: 42, title: "Add widget", isDraft: false, bucket: "ready to merge" }] }],
    };
    const frag = renderDashboard(data, null, { fragment: true });
    expect(frag).not.toMatch(/<!doctype/i);
    expect(frag).not.toMatch(/<html/i);
    expect(frag).not.toMatch(/<head/i);
    expect(frag).not.toMatch(/<body/i);
    expect(frag).toContain("<title>Projects dashboard</title>");
    expect(frag).toContain("<style>");
    expect(frag).toContain("PRs pending");
    expect(frag).toContain("Add widget");
    expect(renderDashboard(data, null)).toMatch(/<!doctype html>/i);
  });

  test("(g) PR rows and decision cards link to GitHub (issues for blocked-issue, pull otherwise)", () => {
    const html = renderDashboard(
      {
        ...base,
        repos: [{ repo: "shipyard", prs: [{ number: 42, title: "Add widget", isDraft: false, bucket: "ready to merge" }] }],
        decisions: [
          { kind: "blocked-issue", repo: "Home", ref: 7, title: "Pick DB", context: "needs call" },
          { kind: "awaiting-merge", repo: "noctiluca", ref: 9, title: "Ship it", context: "waiting" },
        ],
      },
      null,
    );
    expect(html).toContain('href="https://github.com/velascoamo-guillermo/shipyard/pull/42"');
    expect(html).toContain('href="https://github.com/velascoamo-guillermo/Home/issues/7"');
    expect(html).toContain('href="https://github.com/velascoamo-guillermo/noctiluca/pull/9"');
    expect(html).not.toContain("/Home/pull/7");
    expect(html).toContain('rel="noopener"');
  });

  test("(h) repo names are URL-encoded in links", () => {
    const html = renderDashboard(
      { ...base, repos: [{ repo: 'x"y', prs: [{ number: 1, title: "t", isDraft: false, bucket: "ready to merge" }] }] },
      null,
    );
    expect(html).toContain("/x%22y/pull/1");
    expect(html).not.toContain('/x"y/');
  });

  test("(i) decision links: changes-requested goes to pull, repo encoded, every link opens a new tab safely", () => {
    const html = renderDashboard(
      {
        ...base,
        repos: [{ repo: "shipyard", prs: [{ number: 42, title: "Add widget", isDraft: false, bucket: "ready to merge" }] }],
        decisions: [
          { kind: "changes-requested", repo: "portfolio", ref: 3, title: "Fix nav", context: "2 findings" },
          { kind: "blocked-issue", repo: 'a"b', ref: 5, title: "Odd", context: "c" },
        ],
      },
      null,
    );
    expect(html).toContain('href="https://github.com/velascoamo-guillermo/portfolio/pull/3"');
    expect(html).not.toContain("/portfolio/issues/3");
    expect(html).toContain("/a%22b/issues/5");
    expect(html).not.toContain('/a"b/');
    const anchors = html.match(/<a [^>]*href="https:\/\/github\.com[^>]*>/g) ?? [];
    expect(anchors.length).toBe(5); // 1 PR row + 2 per decision card
    for (const a of anchors) {
      expect(a).toContain('target="_blank"');
      expect(a).toContain('rel="noopener"');
    }
  });
});
