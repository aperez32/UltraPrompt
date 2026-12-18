# ULTRAPROMPT

**The perfect tool for throwaway weekend projects you never come back to.**

ULTRAPROMPT runs your coding agents (Claude Code, Copilot CLI, Codex, Cursor,
Antigravity) side by side in one terminal, and turns using them into an
over-the-top arcade: combo meters, XP and levels, 66 achievements, a slot
machine on your prompts, FIGlet banners for every DOUBLE KILL and TESTS GREEN,
a 3D ASCII villain, a barrel-rolling wingman, a mind-reading psychic and a
galaxy that dispenses wisdom. Under the noise sits a live card per agent
(busy, NEEDS YOU, DONE), alerts when one finishes in the background, and a
dashboard of what it all costs.

The agents are the real CLIs, signed in with your own accounts, doing real
work. Only the confetti is fake.

## Quick start

```sh
curl -fsSL https://raw.githubusercontent.com/aperez32/UltraPrompt/master/install.sh | sh
ultraprompt --demo   # a minute-long demo with fake agents: free, no account needed
ultraprompt          # the real thing, in any folder
```

It opens on its title screen with a menu: pick an agent, pick up last time's
sessions, or watch the demo. Alt-n starts another agent any time.

The installer downloads a prebuilt ULTRAPROMPT for your Mac (about 3 MB,
checksum verified): nothing to compile, no Python, no Xcode tools. It uses
your Neovim if it's 0.12 or newer, or downloads Neovim 0.13 into its own
folder. It installs into `~/.local/share/ultraprompt`, puts `ultraprompt` in
`~/.local/bin`, and finishes with `ultraprompt doctor`. `ultraprompt update` installs a
newer release; once a day ULTRAPROMPT checks for one and says so (`UP_NO_UPDATE_CHECK=1` turns that off).
Uninstall: `rm -rf ~/.local/share/ultraprompt ~/.local/bin/ultraprompt`.

**Needs:** macOS 12 or newer,
at least one agent CLI below, and a terminal that sends Alt: on a Mac, turn on
"Option as Alt/Meta" (Ghostty `macos-option-as-alt = true`; iTerm2 and
Terminal.app in the profile's keyboard settings). `ultraprompt doctor` tests
the Alt key and names the fix for your terminal. Your own Neovim config is
never touched: ULTRAPROMPT runs with its own (`NVIM_APPNAME=ultraprompt`).

**From source** (needs Apple's Command Line Tools): `ULTRAPROMPT_FROM_SOURCE=1` with the installer,
or in a clone: `scripts/deps.sh`, then run `bin/ultraprompt`.

## Agents

| Agent | CLI | What ULTRAPROMPT sees |
|---|---|---|
| Claude Code | `claude` | everything: hooks, OpenTelemetry (cost, tokens), status line (context %), resume |
| GitHub Copilot CLI | `copilot` | hooks (via a plugin loaded per session), resume |
| Codex | `codex` | hooks (passed per session), tokens, resume |
| Cursor | `cursor-agent` | tool hooks, prompts and turns from its transcript, approvals from the screen, resume |
| Antigravity | `agy` | hooks (via an added folder), its status line (state, context %), resume |

Every agent is started with ULTRAPROMPT's hooks for that session only: your
own config for each CLI is never edited. Alt-n asks which installed agent to
start (or always opens the last one, once you pick "Don't ask again").

## Keys

Alt keys work from anywhere, even while you type to an agent.

| Key | |
|---|---|
| `Alt-n` / `Alt-Shift-n` | new agent session / always ask which agent |
| `Alt-j` `Alt-k`, `Alt-1`…`Alt-9` | next / previous session, jump to one |
| `Alt-x` | close the current session (asks again while it works) |
| `Alt-h` `Alt-l` / `Alt-w` | previous / next window / pick one, or open one for a project folder |
| `Alt-c` | bring back the sessions you had up last time |
| `Alt-e` | expand / collapse the current session's subagents |
| `Alt-s` / `Alt-a` | stats dashboard / achievements |
| `Alt-r` / `Alt-q` | restart in place (sessions come back) / quit |
| `Ctrl-Enter` | send a queued prompt right now |
| `Ctrl-\ Ctrl-n` | leave the terminal for Neovim's normal mode |

Commands: `:UpNew <agent> [dir]`, `:UpAgent` (pick the agent; Alt-n asks again),
`:UpResume [id|last]`, `:UpContinue`, `:UpStats`, `:UpAchievements`,
`:UpSubagents`, `:UpWindow [dir]`, `:UpWindowClose`, `:UpDemo [1|2]`, `:UpFake [name]` (a free fake agent).

**Windows:** one ULTRAPROMPT holds several, one project each, like browser tabs.
Each has its own folder, agents and sidebar; the bottom left shows how the
others are doing, and their agents make the BREAKING NEWS when they finish,
fail or need you.

```sh
bin/ultraprompt --continue            # reopen last time's sessions
bin/ultraprompt --resume [id|last]    # continue an agent session in here
bin/ultraprompt --demo2               # demo 2, chaos mode
```

## Privacy

Your work stays on your machine. ULTRAPROMPT itself makes one request: once a
day it asks GitHub which release is the latest (`UP_NO_UPDATE_CHECK=1` turns
that off). Agents report to a server inside
ULTRAPROMPT on 127.0.0.1 (random port, a token per run). Its log, in
`~/.local/state/ultraprompt/telemetry/`, keeps counts and sizes, not file
contents, prompt or response text, or account identity. The characters only
know what happened inside ULTRAPROMPT: they never read other projects, agent
transcripts or your shell history. Agents' saved sessions are read only when
you ask to resume one.

## More

- [docs/FEATURES.md](docs/FEATURES.md): the game layer, the characters and the demos
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): agents, telemetry, resume and cleanup
- [docs/EVENTS.md](docs/EVENTS.md) and [docs/TACTICS.md](docs/TACTICS.md): the design notes

## Development

```sh
tests/run features                  # effects, sessions, keys, cleanup, both demos (headless, muted, free)
UP_ONLY=slots tests/run features    # only tests whose name contains "slots"
tests/run agent_codex               # one agent adapter (also agent_copilot, agent_cursor, agent_antigravity)
tests/run claude                    # against real Claude Code (haiku, a few cents)
tests/bench.sh                      # CPU, main-loop lag and memory per scenario in the real TUI
tests/stress.sh                     # everything at once under tmux: lag, key latency, CPU
```

## License

MIT, see [LICENSE](LICENSE). Built on Neovim, claudecode.nvim, a1k0n's
donut.c, 3d-ascii-viewer, Kenney's Space Kit, MediaPipe's face mesh and the
FIGlet fonts: see [THIRD_PARTY.md](THIRD_PARTY.md). Not affiliated with
Anthropic, GitHub, OpenAI, Cursor or Google.
