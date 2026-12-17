#!/bin/sh
# Fetch and build third-party pieces into poc/.deps (not committed):
#   - claudecode.nvim (coder, MIT): Claude Code's IDE protocol for Neovim
#   - donut.c (Andy Sloane / a1k0n, 2006): the original donut-shaped C,
#     extracted verbatim from https://www.a1k0n.net/2006/09/15/obfuscated-c-donut.html
#   - 3d-ascii-viewer (autopawn, MIT): renders OBJ models as donut-style ASCII
#     (plus programs/3d-ascii-viewer-light.patch: settable light direction)
#   - Kenney Space Kit (CC0): the wingman's ship
#   - MediaPipe canonical face mesh (Google, Apache-2.0): DAEMON's face, smoothed and
#     given an opening jaw by tools/make_face.py (trimesh, MIT)
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
DEPS="$DIR/.deps"
MODELS="$DEPS/models"
mkdir -p "$DEPS" "$MODELS"

if [ ! -d "$DEPS/claudecode.nvim" ]; then
  git clone -q --depth 1 https://github.com/coder/claudecode.nvim "$DEPS/claudecode.nvim"
fi

if [ ! -f "$DEPS/donut/donut.c" ]; then
  mkdir -p "$DEPS/donut"
  curl -sfL https://www.a1k0n.net/2006/09/15/obfuscated-c-donut.html | python3 -c '
import sys, re, html
page = sys.stdin.read()
code = html.unescape(re.sub(r"<[^>]+>", "", re.search(r"<pre[^>]*>(.*?)</pre>", page, re.S).group(1)))
assert "main()" in code and "1760" in code, "unexpected page format"
sys.stdout.write(code)' > "$DEPS/donut/donut.c"
fi
if [ ! -x "$DEPS/donut/donut" ] || [ "$DIR/programs/donut-pace.h" -nt "$DEPS/donut/donut" ]; then
  cc -std=gnu89 -w -O2 -include "$DIR/programs/donut-pace.h" -o "$DEPS/donut/donut" "$DEPS/donut/donut.c" -lm
fi

[ -d "$DEPS/3d-ascii-viewer" ] || git clone -q --depth 1 https://github.com/autopawn/3d-ascii-viewer "$DEPS/3d-ascii-viewer"
# small patch: ASCII_VIEWER_LIGHT="x,y,z" overrides the hard-coded light direction
if ! grep -q ASCII_VIEWER_LIGHT "$DEPS/3d-ascii-viewer/src/viewer.c"; then
  git -C "$DEPS/3d-ascii-viewer" apply "$DIR/programs/3d-ascii-viewer-light.patch"
  rm -f "$DEPS/3d-ascii-viewer/3d-ascii-viewer"
fi
[ -x "$DEPS/3d-ascii-viewer/3d-ascii-viewer" ] || make -s -C "$DEPS/3d-ascii-viewer"

if [ ! -d "$MODELS/spacekit" ]; then
  curl -sfL -o "$MODELS/spacekit_2.0.zip" https://opengameart.org/sites/default/files/spacekit_2.0.zip
  unzip -q -o "$MODELS/spacekit_2.0.zip" -d "$MODELS/spacekit"
fi

if [ ! -x "$DEPS/pyenv/bin/python" ]; then
  python3 -m venv "$DEPS/pyenv"
  "$DEPS/pyenv/bin/pip" install -q trimesh numpy
fi
"$DEPS/pyenv/bin/python" -c 'import PIL, pyfiglet' 2>/dev/null || "$DEPS/pyenv/bin/pip" install -q pillow pyfiglet

# FIGlet / TOIlet fonts for banners (shipped with pyfiglet, MIT)
FONTS="calvin_s.flf future.tlf pagga.tlf emboss.tlf smblock.tlf cybermedium.flf small_shadow.flf bulbhead.flf
  ansi_shadow.flf ansi_regular.flf elite.flf slant.flf doom.flf speed.flf graffiti.flf sub-zero.flf rectangles.flf
  delta_corps_priest_1.flf dos_rebel.flf bloody.flf electronic.flf big_money-ne.flf 3d-ascii.flf fire_font-k.flf"
PYFIGLET_FONTS="$("$DEPS/pyenv/bin/python" -c 'import os, pyfiglet; print(os.path.join(os.path.dirname(pyfiglet.__file__), "fonts"))')"
mkdir -p "$DEPS/fonts"
for f in $FONTS; do [ -f "$DEPS/fonts/$f" ] || cp "$PYFIGLET_FONTS/$f" "$DEPS/fonts/"; done
[ -f "$MODELS/canonical_face_model.obj" ] || curl -sfL -o "$MODELS/canonical_face_model.obj" \
  https://raw.githubusercontent.com/google-ai-edge/mediapipe/master/mediapipe/modules/face_geometry/data/canonical_face_model.obj
if [ ! -f "$MODELS/face.json" ] || [ "$DIR/tools/make_face.py" -nt "$MODELS/face.json" ]; then
  "$DEPS/pyenv/bin/python" "$DIR/tools/make_face.py" "$MODELS/canonical_face_model.obj" "$MODELS"
fi
echo "deps ready in $DEPS"
