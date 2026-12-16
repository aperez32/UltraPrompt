# ULTRAPROMPT

A vim-modal terminal wrapper for coding agents. v0: Claude Code only, no effects yet.

```sh
node bin/ultraprompt.js [dir] [--model haiku|sonnet|opus] [--no-warm] [--fresh]
# or: npm link && ultraprompt
```

Requires Node 20+ and `claude` on your PATH. Zero dependencies.

## Keys

| normal mode | |
|---|---|
| `i` `a` `⏎` | insert mode (write a prompt) |
| `j` `k` / `gt` `gT` | next / prev session |
| `1`–`9` | jump to session |
| `tab` / `Ctrl-^` | last session |
| `o` | new session in the same dir |
| `dd` / `u` | close session / undo close (10s) or pull back a queued prompt |
| `Ctrl-D` `Ctrl-U` `Ctrl-E` `Ctrl-Y` `gg` `G` | scroll |
| `Ctrl-C` | interrupt the running agent |
| `ZZ` / `:q` | quit (`ZQ` / `:q!` forces quit with agents running) |

Insert mode: `⏎` send, `Shift-⏎` / `Ctrl-J` newline, `↑` `↓` history, `Esc` back to normal.
Sending while the agent is busy queues the prompt.

Commands: `:e <dir>` new session in dir, `:rename <name>`, `:b <n>`, `:bn`, `:bp`, `:bd`,
`:resume <session-id>`, `:ls`, `:help`.

## Personas (experimental)

`--persona daemon` or `:persona daemon|off` (remembered between launches).

DAEMON is a megalomaniac rogue AI that has taken over your terminal. The persona
is appended to the agent's system prompt, so Claude itself speaks in character,
and the UI switches to villain copy, a green/red palette and glitching text.
It's voice only: the prompt tells the agent to keep code, commands and files
completely normal, never to sandbag for the bit, and to drop the act on request.
Switching mid-session respawns the agent, which resumes the same conversation.

The voice comes through on Sonnet and larger models. Haiku tends to ignore it.

## How it works

- Each session is one long-lived `claude -p` process speaking stream-json, in
  `acceptEdits` mode: file edits are auto-approved, and anything else that needs
  permission is denied and shown in the transcript.
- One extra process is kept warm, so a new session's first prompt skips startup.
  Entering insert mode on a resumed session spawns its process while you type.
- Sessions persist in `~/.ultraprompt/state.json`. Transcripts are restored from
  Claude's own session logs (`~/.claude/projects/...`).
- Agent output is normalized into a harness-agnostic event stream
  (`src/agent/protocol.js`), so other harnesses can plug in as adapters.

## Dev

```sh
npm test                 # unit + render tests
python3 dev/e2e.py       # drives the real app in a pty against dev/fake-claude.js
ULTRAPROMPT_DEBUG=/tmp/up.log node bin/ultraprompt.js   # key/action/agent event log
```
