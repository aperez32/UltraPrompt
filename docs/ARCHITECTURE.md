# How it works

## Agents

Each coding-agent CLI is an adapter in `lua/up/agents/` (the interface is
documented in `agents/init.lua`). An adapter says how to start the CLI, how
to point its hooks and OpenTelemetry at our server for that session only,
and, if it keeps sessions, how to list and resume them. Hooks from other CLIs
arrive at `/hook/<agent>` through a small `curl` shim (`telemetry.hook_shim`)
and are translated into Claude Code's hook vocabulary, which most CLIs copy.
That way the stats, cards and game layer work the same for every agent.
Adapters: Claude Code, GitHub Copilot CLI, Codex, Cursor and Antigravity
(`lua/up/agents/<name>.lua`, each with its own test suite, `tests/run agent_<name>`).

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
`~/.local/state/<app>/telemetry/` (events JSONL per day: numbers and short
identifiers only, from a list of what may be kept, `events.for_log`) with
totals in `stats.json`. The sidebar shows a live card per session
(busy / NEEDS YOU / DONE), alerts toast + chime when a background session
finishes, fails, or needs you (macOS notification when the terminal is
unfocused).

The number moving fastest right now flashes (`lua/up/movers.lua`): every
second each counter's last-10s growth is compared with its own normal pace,
overall and per session. The winner flashes on the dashboard and on that
session's card, the sidebar header names it, and a surge (≥ 3× normal) toasts.

## Bring a session in

`bin/ultraprompt --continue` (or Alt-c / `:UpContinue`) reopens the whole set of
agent sessions you had up last time, in order, with the same one in front.
The set is saved whenever sessions open, close or exit, and on quit (quitting
with none open keeps the previous set); a plain start offers it.

`:UpResume` (or `bin/ultraprompt --resume`) lists your recent sessions from
every agent that keeps them (Claude Code, Copilot CLI, Codex, Cursor,
Antigravity; newest first, with project and title) and continues the one you
pick here with that agent's own resume (`claude --resume <id>` and the like),
in its own folder, with our hooks, telemetry and a sidebar card like any
session. `:UpResume <id>` or `:UpResume last` skip the picker. A session keeps
its id, so its history and its card line up. Close it wherever else it's open
first: two processes on one session would interleave (ULTRAPROMPT refuses
when it can tell). The agents' session stores are read only when you ask:
the picker, `:UpResume`, Alt-c or a restart.

## Cleanup

Every instance starts a small detached watchdog (`tools/reaper.sh`) that
records the processes descended from Neovim once a second. When Neovim is
gone, whether you quit, it crashed, it got `kill -9` or the terminal closed,
the watchdog ends whatever is still running (TERM, then KILL after 2s;
start times are checked so a reused pid is never touched). At startup,
records left by an instance whose watchdog also died are swept. And if the
terminal itself goes away, the Neovim server (which can outlive its UI) quits
too, keeping swap files if there were unsaved edits.

## Drawing

Effects are floating windows over the agents' terminals. A float opened with
`anim.float` belongs to the whole app: flip to another window and it comes along
mid-animation (`anim.follow`). Only floats that take the keyboard (menus) stay.

Three rules keep effects cheap, also after a day of popups:

- Open floats with `anim.float` and color them with `anim.winhl`, never with
  `style = 'minimal'` or `'winhighlight'`: those leave something behind in
  Neovim that slows every later redraw (details in `lua/up/anim.lua`).
- Draw animated colors with `paint.set`, which redraws only the rows that
  changed, once per tick.
- Measure with `tests/bench.sh`, old and new code in turns. `UP_BENCH_AGE=5000`
  is a long session, `UP_BENCH_PROF=<file>` says where the Lua time goes.

Helpers shared by many modules (files, JSON, text, colors) are in
`lua/up/util.lua`.

## What it reuses

| piece | source |
|---|---|
| editor, terminals, keys | Neovim 0.12 (`:terminal`) |
| IDE side (diffs, selection) | [coder/claudecode.nvim](https://github.com/coder/claudecode.nvim) (MIT) |
| telemetry | Claude Code HTTP hooks + status line (`--settings`) and its built-in OpenTelemetry (OTLP/HTTP JSON) |
| spinning donut | a1k0n's original `donut.c` (2006), compiled unmodified |
| banner lettering | FIGlet / TOIlet fonts from [pyfiglet](https://github.com/pwaller/pyfiglet)'s collection (see THIRD_PARTY.md) |
| 3D ASCII renderer | [autopawn/3d-ascii-viewer](https://github.com/autopawn/3d-ascii-viewer) (MIT), plus a 4-line light-direction patch |
| DAEMON's face | MediaPipe canonical face mesh (Apache-2.0), posed by `tools/make_face.py` (trimesh) |
| wingman's ship | Kenney Space Kit (CC0) |
| the psychic's brain | generated by `tools/make_brain.py` (trimesh): no outside model |
| the Elder Spiral | drawn by `galaxy.lua` each frame: no outside model |
| sound | synthesized WAVs through our own small player (`programs/sfx.c`; `afplay` without it), `say` (fixed voices, never enumerated) |
