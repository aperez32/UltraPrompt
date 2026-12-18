# Third-party pieces

ULTRAPROMPT's own code is MIT (see [LICENSE](LICENSE)). It builds on the work
below. None of it is in this repository: `scripts/deps.sh` downloads or builds
each piece into `.deps/` on your machine.

| Piece | Author | License | Used for |
|---|---|---|---|
| [Neovim](https://neovim.io) | Neovim contributors | Apache-2.0 / Vim | the editor, terminals and keys everything runs in |
| [claudecode.nvim](https://github.com/coder/claudecode.nvim) | Coder | MIT | Claude Code's IDE side: diffs, selection, @-mentions |
| [donut.c](https://www.a1k0n.net/2006/09/15/obfuscated-c-donut.html) | Andy Sloane (a1k0n), 2006 | no license stated; credited here | the spinning donut, compiled unmodified (`programs/donut-pace.h` only paces it) |
| [3d-ascii-viewer](https://github.com/autopawn/3d-ascii-viewer) | autopawn | MIT | donut-style ASCII rendering of 3D models; `programs/3d-ascii-viewer-light.patch` adds a settable light direction |
| [Space Kit](https://kenney.nl/assets/space-kit) | Kenney | CC0 | the wingman's ship |
| [MediaPipe canonical face mesh](https://github.com/google-ai-edge/mediapipe) | Google | Apache-2.0 | DAEMON's face. `tools/make_face.py` modifies it: smoothed, posed, given an opening jaw |
| [FIGlet / TOIlet fonts](https://github.com/pwaller/pyfiglet) | their font authors, via pyfiglet | various; credited here | banner lettering (24 fonts) |
| [trimesh](https://github.com/mikedh/trimesh), [NumPy](https://numpy.org), [Pillow](https://python-pillow.org), [pyfiglet](https://github.com/pwaller/pyfiglet) | their authors | MIT / BSD / HPND / MIT | build-time tools: posing models, copying fonts, rendering test screenshots |

The coding-agent CLIs ULTRAPROMPT runs (Claude Code, GitHub Copilot CLI,
Codex, Cursor, Antigravity) are installed and signed in to by you, under their
own terms. ULTRAPROMPT only starts them, in your terminal, with your account.
It isn't affiliated with or endorsed by their makers.
