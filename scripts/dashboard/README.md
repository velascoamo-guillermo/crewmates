# Projects dashboard

Read-only dashboard of pending PRs and decisions across the repos in the config.
Pipeline: gather (gh) -> recommend (claude) -> render (HTML) -> sink.

## On-demand refresh

Running the entrypoint by hand is the on-demand refresh:

```bash
bash scripts/dashboard/refresh.sh                  # local sink, default config
bash scripts/dashboard/refresh.sh --sink artifact  # publish to the private Artifact
bash scripts/dashboard/refresh.sh --config PATH --out PATH
```

Default output: `${XDG_DATA_HOME:-$HOME/.local/share}/projects-dashboard/index.html`.

## Config

`scripts/gh/dashboard.config.json` is a JSON array of `{"repo": "<name>", "board": <project number>}` (repos under velascoamo-guillermo).
To add a repo, append an entry and run `refresh.sh`.

## Sinks

- `local` (default): writes the HTML atomically to `--out`.
- `artifact`: publishes to a private Artifact. The page URL is stored at
  `~/.config/projects-dashboard/artifact-url`. If publishing fails or times out, it falls back to local.

## Schedule (launchd)

```bash
bash scripts/dashboard/install-schedule.sh --dry-run   # print the plist only
bash scripts/dashboard/install-schedule.sh             # install + launchctl bootstrap
bash scripts/dashboard/install-schedule.sh --sink artifact
```

Default cadence: a morning run at 08:00 plus a run every 10800 s (3 h).
Change it with `--hour H`, `--minute M`, `--interval SECS` and re-run the installer
(it replaces the loaded agent). The template is `com.guille.projects-dashboard.plist`
(`StartCalendarInterval` for the morning run, `StartInterval` for the recurring one).

Remove:

```bash
launchctl bootout gui/$(id -u)/com.guille.projects-dashboard
rm ~/Library/LaunchAgents/com.guille.projects-dashboard.plist
```

## Logs

`${XDG_STATE_HOME:-$HOME/.local/state}/projects-dashboard/refresh.log` and `refresh.err.log`.

## Caveats

- The Mac must be awake for a scheduled run; launchd does not run jobs while asleep
  (a missed morning `StartCalendarInterval` run fires on wake, but `StartInterval` runs are skipped while the Mac sleeps). The last published page stays available regardless.
- launchd uses a fixed `PATH` (`~/.local/bin`, `~/.bun/bin`, Homebrew, system dirs). `~/.local/bin` is the default Claude Code install location and must be on the agent's PATH, otherwise `claude` does not resolve and scheduled runs get no recommendations. Edit the installer if `gh`, `bun`, `jq` or `claude` live elsewhere.

## Tests

```bash
bash scripts/dashboard/test-plist.sh
bash scripts/dashboard/test-refresh.sh
```
