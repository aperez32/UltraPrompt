# ULTRAPROMPT proof of concept (Neovim)

ULTRAPROMPT as a Neovim app that wraps the real interactive Claude Code, plus
the overstimulating layer: sounds, banners, flashing colors, a 3D villain,
a barrel-rolling wingman, a fourth-wall psychic, a galaxy sage, and telemetry from Claude Code hooks.

```sh
poc/deps.sh               # fetch + build third-party pieces into poc/.deps
poc/ultraprompt           # NVIM_APPNAME=ultraprompt-poc nvim -u poc/init.lua
poc/ultraprompt --demo    # demo 1, the workday: fake agents, no tokens, its own history
poc/ultraprompt --demo2   # demo 2, chaos mode
poc/ultraprompt --continue          # reopen the sessions you had up last time
poc/ultraprompt --resume [id|last]  # continue a Claude Code session in here (picker without an id)
```

Commands: `:UpClaude [dir]` (new Claude session), `:UpNew <agent> [dir]` (new session with any agent), `:UpResume [id|last]` (continue an existing one here), `:UpContinue` (all of last time's), `:UpClose[!]`, `:UpStats` (telemetry dashboard),
`:UpDemo [1|2]` (the demos, see below), `:UpFake [name]` (a free fake agent session),
`:UpHead [text]` (DAEMON speaks), `:UpRoll` (wingman), `:UpPsychic [read|hands|blackout|prophecy]` (the psychic; in a demo it queues), `:UpSage [line]` (the Elder Spiral speaks; in a demo it queues), `:UpBanner [text]` (a random style), `:UpFlash`,
`:UpDonut`, `:UpSound [name]`.
Keys (work inside Claude too): `<A-n>` new Claude session, `<A-j>`/`<A-k>` next/prev session,
`<A-1>`..`<A-9>` jump, `<A-x>` close the current session (ends it, removes its card; asks
again while it works), `<A-c>` continue the sessions you had up last time, `<A-s>` dashboard,
`<A-a>` achievements, `<A-q>` quit (asks again while agents work), `<A-r>` restart in place
(Claude sessions come back via `--resume`; for picking up code changes); `gt`/`gT` in normal mode; `<C-\><C-n>` leaves terminal mode.
`<C-CR>` in a session with a queued prompt (one you sent while the agent was still working)
forces it through: SEND NOW.

## Bring a session in

`poc/ultraprompt --continue` (or Alt-c / `:UpContinue`) reopens the whole set of
Claude sessions you had up last time, in order, with the same one in front.
The set is saved whenever sessions open, close or exit, and on quit (quitting
with none open keeps the previous set); a plain start offers it.

`:UpResume` (or `poc/ultraprompt --resume`) lists your recent Claude Code
sessions from `~/.claude/projects` (newest first, with project and title) and
continues the one you pick here with `claude --resume <id>`, in its own folder,
with our hooks, telemetry and a sidebar card like any session. `:UpResume <id>`
or `:UpResume last` skip the picker. A session keeps its id, so its history
and its card line up. Close it wherever else it's open first: two processes
on one transcript would interleave (ULTRAPROMPT refuses when it can tell).

## Agents

Each coding-agent CLI is an adapter in `lua/up/agents/` (the interface is
documented in `agents/init.lua`). An adapter says how to start the CLI, how
to point its hooks and OpenTelemetry at our server for that session only,
and, if it keeps sessions, how to list and resume them. Hooks from other CLIs
arrive at `/hook/<agent>` through a small `curl` shim (`telemetry.hook_shim`)
and are translated into Claude Code's hook vocabulary, which most CLIs copy.
That way the stats, cards and game layer work the same for every agent.
Adapters so far: Claude Code. Next: Copilot CLI, Codex, Cursor, Antigravity.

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
contents, no account identity, no prompt or response text from
OpenTelemetry) with totals in `stats.json`. The sidebar shows a live card per session
(busy / NEEDS YOU / DONE), alerts toast + chime when a background session
finishes, fails, or needs you (macOS notification when the terminal is
unfocused).

The number moving fastest right now flashes (`lua/up/movers.lua`): every
second each counter's last-10s growth is compared with its own normal pace,
overall and per session. The winner flashes on the dashboard and on that
session's card, the sidebar header names it, and a surge (≥ 3× normal) toasts.

## The game layer

`lua/up/game.lua` pairs the notable events in [EVENTS.md](EVENTS.md) with
effects by tier, each rule with a cooldown, using the tactics in
[TACTICS.md](TACTICS.md):

- **combo meter** (`combo.lua`): prompts within 90s of each other chain a
  combo (rising notes, COMBO ×3/5/8/13/21 banners, coins, the wingman at ×8);
  every tool call scores points × combo, failures still get "+5 for trying";
  the meter drains in the sidebar, and a high score gets its own banner
- **XP and levels** (`xp.lua`): prompts, tool calls (failures earn a little),
  turns, lines and every notable event pay XP, multiplied by the live combo.
  Levels come fast, then slow hard (120 XP for LV 2, about 7,500 from LV 10
  to 11), and a rule's bonus shrinks each time it fires in a day (full, 1/2,
  1/3...), so steady work levels you, not farming one trick; the bar starts
  20% full; titles climb from Prompt Intern through 10x Vibe Lord to
  Touched Grass Once. Level and bar sit at the top of the sidebar with "+N XP"
  rising off it; LEVEL UP banners, PROMOTED stamps with a wingman radio call,
  and DAEMON at levels 5, 10 and 20. Demos level up on a throwaway progression
- **achievements** (`achievements.lua`): 66, unlocked once and kept, in four
  rarities (common 25 XP, rare 75, epic 200, legendary 500), from game rules
  (some after N times), all-time counters, levels and slot outcomes. A
  console-style box slides up from the bottom with a chime; legendary ones
  also get a LEGENDARY banner and coins; secret ones show as ??? until earned.
  Alt-a / `:UpAchievements` lists them
- **juice** (`juice.lua`): numbers rising off session cards, coin showers and
  confetti on a see-through layer, float shake, impact flashes, a rising tick
  per tool call
- **rules**: big / huge / monster edits, demolition, tilt, red → green, first
  try, flawless, commits, pushes, PRs, danger commands, scary permission asks,
  double / triple kill, all clear, speedrun, marathon, swarm, context 50/75/90%,
  memory wipe, spend and token milestones, full house, lazy / rage / polite
  prompts, night owl, good morning, welcome back
- **you, in the app** (`human.lua`): what you do in ULTRAPROMPT itself. Keys
  are counted, never kept. A burst of session switches (each at most 3s after
  the last) climbs a ladder: CHANNEL SURFING at 5, SWITCH FRENZY 10, CAN'T
  DECIDE 20 (the wingman), DAEMON at 35 ("you are pacing the hallway"), ZAPPING
  50, SPIN CYCLE 70, CENTRIFUGE 95 and VERTIGO at 120. Also PING PONG between
  two sessions, a GRAND TOUR of all of them, checking on a working agent
  (watched pot), typing speed and KEYBOARD WARRIOR, Esc and Backspace mashing,
  walking away and coming back, "are you still there?", and closing a session
  right after opening it. A prompt sent while the agent works is QUEUED;
  Ctrl-Enter forces it in: a SEND NOW slam (shake, white flash, boom), counting
  up if you keep doing it
- **voices**: DAEMON outranks the wingman. A radio call that lands while DAEMON
  talks waits for him to finish (and is dropped if it would be more than 5s
  late), so his lines are never cut off
- **banners** (`banner.lua`): ten styles placed around the stage (never over
  the sidebar): slam, stamp, slide, ticker, neon, glitch, fire, drop, zoom,
  assemble; up to two at once without overlapping, the rest queued by
  importance. Lettering comes from 24 FIGlet/TOIlet fonts (ANSI Shadow, DOS
  Rebel, Bloody, Future, Pagga…, shipped with pyfiglet, MIT) read by
  `figlet.lua`, honoring each font's layout and skipping fonts that lack a
  character. Events pick a fitting style (stamps for shipping, glitch for bad
  news, fire for streaks); the rest are random, never the same twice in a row
- **THE GREAT GREPPO** (`psychic.lua`): an original fourth-wall psychic, a
  levitating 3D ASCII brain with psychic ripples. When you come back to your
  desk it "reads your mind": meta commentary on how you have been using the
  app since it started (switching sessions, mashing Esc, holding backspace,
  walking away, approving permissions without reading them, your shortest
  prompts quoted back at you, shouting, saying please, typing speed), filled in
  with the app's own numbers when it hasn't watched you long. It tells you to
  take your hands off the keyboard when you keep checking on a working agent,
  then switches your sessions "with its mind" (touch a key and it knows);
  after an all-caps prompt, now and then "quits" the app to a fake shell
  prompt; and once in a while names the first word of your next prompt
  (PROPHECY FULFILLED, or the spirits misheard you). It only knows what
  ULTRAPROMPT saw: it never reads other projects, Claude transcripts or shell
  history, and what it watches stays in memory until you quit
- **THE ELDER SPIRAL** (`galaxy.lua`): an original sage who is a spiral
  galaxy, with lines like "He who controls the prompts controls the
  universe." It speaks at all-time prompt milestones (100, 250, 500,
  1,000…), now and then after a 10-minute marathon turn, and rarely at random
  once you have sent a few prompts. A few thousand stars on two logarithmic
  arms around a golden core, with pink nebulae, tilted and turning; every
  cell is shaded by the starlight landing in it, donut-style. It spins in out
  of a point of light, its core pulses as it speaks (a voice from across the
  void: macOS's Grandpa slowed, doubled and drowned in reverb by
  `tools/voice_fx.py`, rendered while it spins in and cached),
  and it collapses back to a point when it is done. No model file: drawn in
  Lua each frame
- **PROMPT SLOTS** (`slots.lua`): some prompts pull a slot machine (near
  misses, losses disguised as wins, anticipation) somewhere new each time;
  `:UpSlots [outcome]`

## Demos

Two demos, free (fake agents from `tools/fake_agent.py`: scripted
transcripts, no model), each about a minute. The fake agents report the same
hooks, OpenTelemetry and status line a real Claude Code session does, through
the real pipeline, so everything on screen is the real thing reacting.

- **Demo 1, the workday** (`poc/ultraprompt --demo`, `:UpDemo`): three agents
  get prompts; sidebar cards, done / needs-you / failed alerts, a BIG EDIT,
  the donut while they all work, the psychic switching your sessions with
  its mind, DAEMON demanding you approve `terraform apply`, TESTS RED then
  GREEN, a slot near miss, DOUBLE KILL, then the wingman, KILL STREAK,
  DAEMON's verdict, the psychic foretelling "ship it" (PROPHECY FULFILLED), a
  jackpot and the dashboard.
- **Demo 2, chaos mode** (`poc/ultraprompt --demo2`, `:UpDemo 2`): prompts
  chained to COMBO ×13 (HEATING UP, ON FIRE, RAMPAGE with the wingman,
  GODLIKE), lazy / all-caps / polite / essay prompts (the all-caps one makes
  the psychic fake a quit to your shell), an interrupt. A shipper
  (FIRST TRY, COMMITTED, SHIPPED, PR OPENED, FLAWLESS), a wrecker (TILT,
  `rm -rf` with DAEMON's blessing, HUGE EDIT, MONSTER DIFF, DEMOLITION, BIG
  TURN) and a thinker (research mode, the web, a plan, SWARM, context
  50/75/90%, MEMORY WIPE, spend and token milestones). A slot triple and a
  fake "WIN!", TRIPLE KILL, DAEMON's verdict, the psychic reading how you
  prompted (it quotes your laziest prompts back) and a NEW HIGH SCORE.
  `:UpPsychic` during a demo waits its turn on the demo's stage.

Afterwards the fake agents stay up: type anything into them for more.
`--demo`/`--demo2` keep their own history; `:UpDemo` inside the app doesn't
save telemetry for the rest of that run, and demo 2's high score is a
throwaway scoreboard. Banners queue by importance instead of wiping each
other out.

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
| banner lettering | FIGlet / TOIlet fonts shipped with [pyfiglet](https://github.com/pwaller/pyfiglet) (MIT) |
| 3D ASCII renderer | [autopawn/3d-ascii-viewer](https://github.com/autopawn/3d-ascii-viewer) (MIT), plus a 4-line light-direction patch |
| DAEMON's face | MediaPipe canonical face mesh (Apache-2.0), posed by `tools/make_face.py` (trimesh) |
| wingman's ship | Kenney Space Kit (CC0) |
| the psychic's brain | generated by `tools/make_brain.py` (trimesh): no outside model |
| the Elder Spiral | drawn by `galaxy.lua` each frame: no outside model |
| sound | `afplay` (synthesized WAVs), `say` (fixed voices, never enumerated) |

## Tests

```sh
poc/tests/run features   # effects, sessions, keys, cleanup, fake agent, both demos (headless, muted)
UP_ONLY=slots poc/tests/run features   # only the tests whose name contains "slots"
poc/tests/bench.sh       # CPU, child CPU, main-loop lag and Lua heap per scenario in the real TUI
poc/tests/run claude     # real Claude Code: hooks, Shift-Enter, status line, claudecode.nvim (haiku, a few cents)
poc/tests/stress.sh      # everything at once in a real TUI under tmux: lag, key latency, CPU
python3 poc/tools/ansi2png.py capture.ansi out.png   # look at a `tmux capture-pane -e` frame
```
