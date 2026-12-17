# ULTRAPROMPT proof of concept (Neovim)

ULTRAPROMPT as a Neovim app that wraps the real interactive Claude Code, plus
the overstimulating layer: sounds, banners, flashing colors, a 3D villain,
a barrel-rolling wingman, and telemetry from Claude Code hooks.

```sh
poc/deps.sh               # fetch + build third-party pieces into poc/.deps
poc/ultraprompt           # NVIM_APPNAME=ultraprompt-poc nvim -u poc/init.lua
poc/ultraprompt --demo    # the demo: fake agents, no tokens, its own history
```

Commands: `:UpClaude [dir]` (new Claude session), `:UpStats` (telemetry dashboard),
`:UpDemo` (the demo, see below), `:UpFake [name]` (a free fake agent session),
`:UpHead [text]` (DAEMON speaks), `:UpRoll` (wingman), `:UpBanner [text]`, `:UpFlash`,
`:UpDonut`, `:UpSound [name]`.
Keys (work inside Claude too): `<A-j>`/`<A-k>` next/prev session, `<A-1>`..`<A-9>` jump,
`<A-s>` dashboard; `gt`/`gT` in normal mode; `<C-\><C-n>` leaves terminal mode.

## Telemetry

Each session we launch reports to a local HTTP server inside Neovim (127.0.0.1,
random port, per-run token), nothing leaves the machine:

- **hooks**: 25 Claude Code hook events as HTTP hooks (empty 200 = no decision, so
  they never change Claude's behavior); `SessionStart`/`Setup` only take command
  hooks, so those post with `curl` in the background. Behavior-changing events
  (worktree create/remove, message display, elicitation, config/model gates) are
  deliberately not hooked. `Interrupt` is added on Claude Code >= 2.1.335.
- **OpenTelemetry** (env for our sessions only): per API request cost, tokens,
  cache, TTFT, duration; per tool result duration/sizes; lines, commits, PRs,
  active time; plus Claude's internal events (hooks, plugins, MCP).
- **status line**: context window %, rate limits; our reply shows inside Claude.

Everything becomes one event stream (`lua/up/events.lua`), aggregated per
session / today / all time (`lua/up/stats.lua`), logged to
`~/.local/state/<app>/telemetry/` (events JSONL per day, slimmed: no file
contents) with totals in `stats.json`. The sidebar shows a live card per session
(busy / NEEDS YOU / DONE), alerts toast + chime when a background session
finishes, fails, or needs you (macOS notification when the terminal is
unfocused).

The number moving fastest right now flashes (`lua/up/movers.lua`): every
second each counter's last-10s growth is compared with its own normal pace,
overall and per session. The winner flashes on the dashboard and on that
session's card, the sidebar header names it, and a surge (≥ 3× normal) toasts.

## Demo

`poc/ultraprompt --demo` (or `:UpDemo`) runs about 45 seconds of everything at
once, for free: three fake agents (`tools/fake_agent.py`: a scripted transcript,
no model) get prompts typed into them and report the same hooks, OpenTelemetry
and status line a real Claude Code session does, through the real pipeline.
On top of that: sidebar cards, done / needs-you / failed alerts, diff banners,
the donut while they all work, DAEMON demanding you approve `terraform apply`
(the demo approves it), a GREEN banner when the failing tests pass, then the
wingman, a KILL STREAK, DAEMON's verdict and the dashboard. Afterwards the fake
agents stay up: type anything into them for more. `--demo` keeps its own
history; `:UpDemo` inside the app doesn't save telemetry for the rest of that run.

## Cleanup

Every instance starts a small detached watchdog (`tools/reaper.sh`) that
records the processes descended from Neovim once a second. When Neovim is
gone, whether you quit, it crashed, it got `kill -9` or the terminal closed,
the watchdog ends whatever is still running (TERM, then KILL after 2s;
start times are checked so a reused pid is never touched). At startup,
records left by an instance whose watchdog also died are swept. And if the
terminal itself goes away, the Neovim server (which can outlive its UI) quits
too, keeping swap files if there were unsaved edits.

## What it reuses

| piece | source |
|---|---|
| editor, terminals, keys | Neovim 0.12 (`:terminal`) |
| IDE side (diffs, selection) | [coder/claudecode.nvim](https://github.com/coder/claudecode.nvim) (MIT) |
| telemetry | Claude Code HTTP hooks + status line (`--settings`) and its built-in OpenTelemetry (OTLP/HTTP JSON) |
| spinning donut | a1k0n's original `donut.c` (2006), compiled unmodified |
| 3D ASCII renderer | [autopawn/3d-ascii-viewer](https://github.com/autopawn/3d-ascii-viewer) (MIT), plus a 4-line light-direction patch |
| DAEMON's face | MediaPipe canonical face mesh (Apache-2.0), posed by `tools/make_face.py` (trimesh) |
| wingman's ship | Kenney Space Kit (CC0) |
| sound | `afplay` (synthesized WAVs), `say` (fixed voices, never enumerated) |

## Tests

```sh
poc/tests/run features   # effects, sessions, keys, cleanup, fake agent, the whole demo (headless, muted)
poc/tests/run claude     # real Claude Code: hooks, Shift-Enter, status line, claudecode.nvim (haiku, a few cents)
poc/tests/stress.sh      # everything at once in a real TUI under tmux: lag, key latency, CPU
python3 poc/tools/ansi2png.py capture.ansi out.png   # look at a `tmux capture-pane -e` frame
```
