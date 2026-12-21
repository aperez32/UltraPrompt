# ULTRAPROMPT

**The perfect tool for throwaway weekend projects you never come back to.**

<!-- demo GIF goes here: docs/media/ultraprompt.gif, cut from a real recording -->

Run Claude Code, Codex, Cursor, Copilot CLI and Antigravity side by side in one
terminal, and get a slot machine for it.

```sh
curl -fsSL https://raw.githubusercontent.com/aperez32/UltraPrompt/master/install.sh | sh
ultraprompt
```

Or with Homebrew on Apple Silicon: `brew install aperez32/tap/ultraprompt`.

macOS 12 or newer. Nothing to compile, about 4 MB. No agent installed yet?
`ultraprompt --demo` runs on fake ones: free, no account needed.

## What you get

**The useful part**

- **A card per agent:** working, NEEDS YOU or DONE, with what it's doing right now,
  its subagents and lines changed, plus cost and context when the agent reports them.
- **Alerts** when an agent in the background finishes, fails or needs an answer.
- **A window per project**, each with its own folder and agents. Flip between
  them like browser tabs.
- **Everything comes back:** restart or quit, and your sessions resume where they were.
- **A dashboard** of what they've done and what it cost, today and all time.

**The other part**

- Combos, XP, levels and 66 achievements for prompting.
- A slot machine that your prompts sometimes pull.
- DOUBLE KILL when two agents finish together. GREEN when failing tests finally pass.
- DAEMON, a 3D ASCII villain who approves of your `rm -rf`. A wingman who
  barrel-rolls through your terminal. A psychic. A galaxy with opinions.

The agents are the real CLIs, signed in with your own accounts, doing real work.
Only the confetti is fake.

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
| `Alt-x` / `Alt-Shift-x` | close the current session / the whole window (both ask again while agents work) |
| `Alt-h` `Alt-l` / `Alt-w` | previous / next window / pick one, or open one for a project folder |
| `Alt-c` | bring back the sessions you had up last time |
| `Alt-e` | expand / collapse the current session's subagents |
| `Alt-s` / `Alt-a` | stats dashboard / achievements |
| `Alt-r` / `Alt-q` | restart in place (sessions come back) / quit |
| `Ctrl-Enter` | send a queued prompt right now |
| `Ctrl-\ Ctrl-n` | leave the terminal for Neovim's normal mode |

Commands: `:UpNew <agent> [dir]`, `:UpAgent` (pick the agent; Alt-n asks again),
`:UpResume [id|last]`, `:UpContinue`, `:UpStats`, `:UpAchievements`,
`:UpSubagents`, `:UpWindow [dir]`, `:UpWindowClose`, `:UpDemo [1|2|tour]`, `:UpTour`, `:UpFake [name]` (a free fake agent).

**Windows:** one ULTRAPROMPT holds several, one project each, like browser tabs.
Each has its own folder, agents and sidebar; the bottom left shows how the
others are doing, and their agents make the BREAKING NEWS when they finish,
fail or need you.

```sh
ultraprompt --continue            # reopen last time's sessions
ultraprompt --resume [id|last]    # continue an agent session in here
ultraprompt --demo2               # demo 2, chaos mode
ultraprompt --tour                # every feature once, checked off as it happens (about 3 minutes)
```

## Install details

- **Alt keys:** your terminal has to send Alt. On a Mac, turn on "Option as
  Alt/Meta" (Ghostty: `macos-option-as-alt = true`; iTerm2 and Terminal.app: in
  the profile's keyboard settings). `ultraprompt doctor` tests it and names the
  fix for your terminal.
- **Neovim:** it uses yours if it's 0.12 or newer, or downloads 0.13 into its own
  folder. Your own Neovim config is never touched.
- **Where it goes:** `~/.local/share/ultraprompt`, and the command in
  `~/.local/bin`. Downloads are checksum verified. Homebrew installs it the usual
  Homebrew way and brings its own Neovim.
- **Update:** `ultraprompt update` (with Homebrew it runs `brew upgrade` for you).
  It tells you when there's a new version.
- **Uninstall:** `rm -rf ~/.local/share/ultraprompt ~/.local/bin/ultraprompt`, or
  `brew uninstall ultraprompt`
- **From source** (needs Apple's Command Line Tools): `ULTRAPROMPT_FROM_SOURCE=1`
  with the installer, or in a clone: `scripts/deps.sh`, then `bin/ultraprompt`.

## Privacy

Your work stays on your machine. ULTRAPROMPT itself makes one request: once a
day it asks GitHub which release is the latest (`UP_NO_UPDATE_CHECK=1` turns
that off).

Agents report to a server inside ULTRAPROMPT on 127.0.0.1 (random port, a token
per run). Its log, in `~/.local/state/ultraprompt/telemetry/`, keeps numbers and
short names (tools, models, session ids): never prompts, replies, commands,
output, file contents, paths or who you are. The characters only know what
happened inside ULTRAPROMPT: they never read other projects, agent transcripts
or your shell history. Agents' saved sessions are read only when you ask to
resume one.

## More

- [docs/FEATURES.md](docs/FEATURES.md): the game layer, the characters and the demos
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): agents, telemetry, resume and cleanup
- [docs/EVENTS.md](docs/EVENTS.md) and [docs/TACTICS.md](docs/TACTICS.md): the design notes

## Development

```sh
tests/run features                  # effects, sessions, keys, cleanup, both demos and the tour (headless, muted, free)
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
