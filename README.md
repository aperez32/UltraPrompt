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
git clone https://github.com/aperez32/UltraPrompt.git ultraprompt
cd ultraprompt
scripts/deps.sh          # fetch and build the third-party pieces into .deps/
bin/ultraprompt doctor   # check Neovim, agents, your terminal and the Alt key
bin/ultraprompt --demo   # a minute-long demo with fake agents: free, no account needed
bin/ultraprompt          # the real thing, in any folder
```

Put `bin/ultraprompt` on your PATH (e.g. `ln -s "$PWD/bin/ultraprompt" ~/.local/bin/`)
to start it anywhere. Press **Alt-n** to start an agent.

**Needs:** Neovim 0.12 or newer, at least one agent CLI below, and a terminal
that sends Alt (on macOS turn on "Option as Alt/Meta": Ghostty
`macos-option-as-alt = true`, iTerm2 and Terminal.app in the profile's
keyboard settings; `ultraprompt doctor` tests it and names the fix). `scripts/deps.sh` also needs git, curl, a C compiler,
make, unzip and Python 3. Your own Neovim config is never touched: ULTRAPROMPT
runs with its own (`NVIM_APPNAME=ultraprompt`).

**Platforms:** macOS. Linux runs, but sound, speech and desktop notifications
are macOS-only for now.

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
| `Alt-c` | bring back the sessions you had up last time |
| `Alt-e` | expand / collapse the current session's subagents |
| `Alt-s` / `Alt-a` | stats dashboard / achievements |
| `Alt-r` / `Alt-q` | restart in place (sessions come back) / quit |
| `Ctrl-Enter` | send a queued prompt right now |
| `Ctrl-\ Ctrl-n` | leave the terminal for Neovim's normal mode |

Commands: `:UpNew <agent> [dir]`, `:UpAgent` (pick the agent; Alt-n asks again),
`:UpResume [id|last]`, `:UpContinue`, `:UpStats`, `:UpAchievements`,
`:UpSubagents`, `:UpDemo [1|2]`, `:UpFake [name]` (a free fake agent).

```sh
bin/ultraprompt --continue            # reopen last time's sessions
bin/ultraprompt --resume [id|last]    # continue an agent session in here
bin/ultraprompt --demo2               # demo 2, chaos mode
```

## Privacy

Everything stays on your machine. Agents report to a server inside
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
