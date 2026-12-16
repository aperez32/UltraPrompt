# ULTRAPROMPT proof of concept (Neovim)

ULTRAPROMPT as a Neovim app that wraps the real interactive Claude Code, plus
the overstimulating layer: sounds, banners, flashing colors, a 3D villain,
a barrel-rolling wingman, and telemetry from Claude Code hooks.

```sh
poc/deps.sh          # fetch + build third-party pieces into poc/.deps
poc/ultraprompt      # NVIM_APPNAME=ultraprompt-poc nvim -u poc/init.lua
```

Commands: `:UpClaude [dir]` (new Claude session), `:UpHead [text]` (DAEMON speaks),
`:UpRoll` (wingman), `:UpBanner [text]`, `:UpFlash`, `:UpSound [name]`, `:UpDemo`.
Keys: `<A-j>`/`<A-k>` or `gt`/`gT` switch sessions; `<C-\><C-n>` leaves terminal mode.

## What it reuses

| piece | source |
|---|---|
| editor, terminals, keys | Neovim 0.12 (`:terminal`) |
| IDE side (diffs, selection) | [coder/claudecode.nvim](https://github.com/coder/claudecode.nvim) (MIT) |
| telemetry | Claude Code hooks + status line via `--settings`, over a unix socket (`nc -U`) |
| spinning donut | a1k0n's original `donut.c` (2006), compiled unmodified |
| 3D ASCII renderer | [autopawn/3d-ascii-viewer](https://github.com/autopawn/3d-ascii-viewer) (MIT), plus a 4-line light-direction patch |
| DAEMON's face | MediaPipe canonical face mesh (Apache-2.0), posed by `tools/make_face.py` (trimesh) |
| wingman's ship | Kenney Space Kit (CC0) |
| sound | `afplay` (synthesized WAVs), `say` (fixed voices, never enumerated) |

## Tests

```sh
poc/tests/run features   # effects, sessions, keys (headless, muted)
poc/tests/run claude     # real Claude Code: hooks, Shift-Enter, status line, claudecode.nvim (haiku, a few cents)
poc/tests/stress.sh      # everything at once in a real TUI under tmux: lag, key latency, CPU
python3 poc/tools/ansi2png.py capture.ansi out.png   # look at a `tmux capture-pane -e` frame
```
