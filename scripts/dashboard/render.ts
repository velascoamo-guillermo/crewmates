export type Bucket = "BLOCKER" | "back to impl" | "ready to merge" | "needs you" | "CI pending/stale";

export interface DashboardPr {
  number: number;
  title: string;
  isDraft: boolean;
  bucket: Bucket;
}

export interface DashboardRepo {
  repo: string;
  error?: string;
  decisionsError?: string;
  prs: DashboardPr[];
}

export interface DashboardDecision {
  kind: "blocked-issue" | "changes-requested" | "awaiting-merge";
  repo: string;
  ref: number;
  title: string;
  context: string;
}

export interface DashboardData {
  generatedAt: string;
  repos: DashboardRepo[];
  decisions: DashboardDecision[];
}

export interface Recommendation {
  options: string[];
  preferred: number;
  why: string;
}

export interface Recommendations {
  byRef: Record<string, Recommendation>;
}

const esc = (s: string): string =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");

/** GitHub owner for building issue/PR links. All watched repos live under this account. */
const OWNER = "velascoamo-guillermo";
const prUrl = (repo: string, n: number): string => `https://github.com/${OWNER}/${encodeURIComponent(repo)}/pull/${n}`;
/** blocked-issue decisions point at an issue; changes-requested / awaiting-merge point at a PR. */
const decisionUrl = (kind: string, repo: string, ref: number): string =>
  `https://github.com/${OWNER}/${encodeURIComponent(repo)}/${kind === "blocked-issue" ? "issues" : "pull"}/${ref}`;

const CSS = `
:root{--bg:#fff;--fg:#1c1c1e;--muted:#6b6b70;--card:#f5f5f7;--line:#dcdce0;--accent:#0a64d6;
--blocker:#c62828;--impl:#b45309;--ready:#1b7f3b;--you:#6d28d9;--ci:#6b6b70}
@media (prefers-color-scheme:dark){:root{--bg:#161618;--fg:#f2f2f4;--muted:#9a9aa2;--card:#222226;--line:#34343a;--accent:#6aa8ff;
--blocker:#ff6b6b;--impl:#f5a524;--ready:#4cd47a;--you:#b794f6;--ci:#9a9aa2}}
body{margin:0 auto;max-width:860px;padding:16px;background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,sans-serif}
h1{font-size:1.4rem}h2{font-size:1.1rem;margin-top:2rem;border-bottom:1px solid var(--line);padding-bottom:4px}
.muted{color:var(--muted)}.row{display:flex;gap:10px;align-items:baseline;padding:6px 0;border-bottom:1px solid var(--line)}
.repo{min-width:9em;font-weight:600}.flag{font-size:.8rem;font-weight:600;padding:1px 8px;border-radius:99px;border:1px solid currentColor;white-space:nowrap}
[data-bucket="BLOCKER"]{color:var(--blocker)}[data-bucket="back to impl"]{color:var(--impl)}
[data-bucket="ready to merge"]{color:var(--ready)}[data-bucket="needs you"]{color:var(--you)}[data-bucket="CI pending/stale"]{color:var(--ci)}
.note{background:var(--card);border-left:3px solid var(--impl);padding:6px 10px;margin:6px 0}
.card{background:var(--card);border-radius:8px;padding:10px 14px;margin:10px 0}.card h3{margin:0 0 4px;font-size:1rem}
.option{margin:2px 0}.option.preferred{font-weight:700;color:var(--accent)}.why{font-style:italic}
.clear{background:var(--card);padding:12px;border-radius:8px}
a.lnk{color:var(--accent);text-decoration:none}a.lnk:hover{text-decoration:underline}
.card h3 a.lnk{color:inherit}.card h3 a.lnk:hover{color:var(--accent)}
.gh{font-size:.8rem;color:var(--muted);text-decoration:none;white-space:nowrap}.gh:hover{color:var(--accent);text-decoration:underline}
`;

const FLAG_LABEL: Record<Bucket, string> = {
  BLOCKER: "BLOCKER",
  "back to impl": "back to impl",
  "ready to merge": "ready to merge",
  "needs you": "needs you",
  "CI pending/stale": "CI pending/stale",
};

function renderRepo(r: DashboardRepo): string {
  const notes: string[] = [];
  if (r.error) notes.push(`<div class="note">${esc(r.repo)}: data unavailable (${esc(r.error)})</div>`);
  if (r.decisionsError) notes.push(`<div class="note">${esc(r.repo)}: decisions data unavailable (${esc(r.decisionsError)})</div>`);
  const rows = r.prs.map(
    (p) =>
      `<div class="row"><span class="repo">${esc(r.repo)}</span>` +
      `<span><a class="lnk" href="${prUrl(r.repo, p.number)}" target="_blank" rel="noopener">#${p.number} ${esc(p.title)}</a>${p.isDraft ? ' <span class="muted">(draft)</span>' : ""}</span>` +
      `<span class="flag" data-bucket="${esc(p.bucket)}">${esc(FLAG_LABEL[p.bucket] ?? p.bucket)}</span></div>`,
  );
  return notes.join("") + rows.join("");
}

function renderDecision(d: DashboardDecision, recs: Recommendations | null): string {
  const rec = recs?.byRef[`${d.repo}#${d.ref}`];
  let recHtml = "";
  if (rec) {
    const opts = rec.options
      .map((o, i) =>
        i === rec.preferred
          ? `<li class="option preferred" aria-label="preferred">${esc(o)} (recommended)</li>`
          : `<li class="option">${esc(o)}</li>`,
      )
      .join("");
    recHtml = `<ul>${opts}</ul><div class="why">${esc(rec.why)}</div>`;
  }
  const url = decisionUrl(d.kind, d.repo, d.ref);
  return `<div class="card"><h3><a class="lnk" href="${url}" target="_blank" rel="noopener">${esc(d.repo)}#${d.ref} ${esc(d.title)}</a></h3>` +
    `<div class="muted">${esc(d.kind)} · <a class="gh" href="${url}" target="_blank" rel="noopener">open on GitHub ↗</a></div>` +
    `<p>${esc(d.context)}</p>${recHtml}</div>`;
}

export interface RenderOptions {
  /** Skeleton-less output (title + style + body markup) for the Artifact sink, which supplies its own document. */
  fragment?: boolean;
}

export function renderDashboard(data: DashboardData, recs: Recommendations | null, opts: RenderOptions = {}): string {
  const hasPrs = data.repos.some((r) => r.prs.length > 0);
  const repoHtml = data.repos.map(renderRepo).join("");
  const prs = repoHtml || hasPrs ? repoHtml : `<div class="clear">All clear: no PRs pending.</div>`;
  const decisions = data.decisions.length
    ? data.decisions.map((d) => renderDecision(d, recs)).join("")
    : `<div class="clear">All clear: nothing needs your decision.</div>`;
  const content = `<h1>Projects dashboard</h1><div class="muted">Generated ${esc(data.generatedAt)}</div>
<h2>PRs pending</h2>${prs}
<h2>Decisions for you</h2>${decisions}
`;
  if (opts.fragment) return `<title>Projects dashboard</title><style>${CSS}</style>\n${content}`;
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark"><title>Projects dashboard</title><style>${CSS}</style></head>
<body>${content}</body></html>
`;
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  const fragment = args.includes("--fragment");
  const [dataPath, recsPath] = args.filter((a) => a !== "--fragment");
  if (!dataPath) {
    console.error("usage: bun render.ts [--fragment] <data.json> [recs.json] > out.html");
    process.exit(2);
  }
  const data = (await Bun.file(dataPath).json()) as DashboardData;
  const recs = recsPath ? ((await Bun.file(recsPath).json()) as Recommendations) : null;
  process.stdout.write(renderDashboard(data, recs, { fragment }));
}
