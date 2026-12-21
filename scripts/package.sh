#!/bin/sh
# Pack a ready-to-run ULTRAPROMPT for this Mac's CPU (run scripts/deps.sh first):
#
#   scripts/package.sh <version> [out dir]   -> dist/ultraprompt-darwin-<arch>.tar.gz (+ .sha256)
#
# The tarball is the app (the repo's tracked files at HEAD), a VERSION file,
# the fixed voice lines pre-rendered (voices/, tools/voices.lua),
# and only the built pieces the app reads at runtime: claudecode.nvim, the
# donut, sound player and 3d-ascii-viewer binaries, the banner fonts and the models.
# Left out: build-time things (the Python environment, sources, zips): the
# Elder Spiral's fixed lines keep their effect as files; only lines built at
# runtime (with your numbers) fall back to his plain voice. Asset names carry no version,
# so the installer can always ask for releases/latest/download/<name>.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: scripts/package.sh <version> [out dir]}"
OUT="${2:-$ROOT/dist}"
ARCH="$(uname -m)"
NAME="ultraprompt-darwin-$ARCH"
STAGE="$OUT/ultraprompt"
DEPS="$ROOT/.deps"
D="$STAGE/.deps"

for f in "$DEPS/donut/donut" "$DEPS/sfx/sfx" "$DEPS/3d-ascii-viewer/3d-ascii-viewer" "$DEPS/models/face.json" "$DEPS/claudecode.nvim/lua"; do
  [ -e "$f" ] || { echo "missing $f: run scripts/deps.sh first" >&2; exit 1; }
done

rm -rf "$STAGE" "$OUT/$NAME.tar.gz" "$OUT/$NAME.tar.gz.sha256"
mkdir -p "$STAGE"
git -C "$ROOT" archive HEAD | tar -x -C "$STAGE"
echo "$VERSION" > "$STAGE/VERSION"

mkdir -p "$D/donut" "$D/sfx" "$D/3d-ascii-viewer" "$D/fonts" "$D/models/spacekit/Models/OBJ format"
cp "$DEPS/donut/donut" "$D/donut/"
cp "$DEPS/sfx/sfx" "$D/sfx/"
cp "$DEPS/3d-ascii-viewer/3d-ascii-viewer" "$D/3d-ascii-viewer/"
cp "$DEPS/fonts/"* "$D/fonts/"
cp "$DEPS"/models/face_t*.obj "$DEPS/models/face.json" "$DEPS/models/brain.obj" "$D/models/"
cp "$DEPS/models/spacekit/Models/OBJ format/craft_speederA.obj" "$DEPS/models/spacekit/Models/OBJ format/craft_speederA.mtl" \
  "$D/models/spacekit/Models/OBJ format/"
mkdir -p "$D/claudecode.nvim"
cp -R "$DEPS/claudecode.nvim/lua" "$DEPS/claudecode.nvim/plugin" "$DEPS/claudecode.nvim/LICENSE" "$D/claudecode.nvim/"

# every fixed voice line, rendered in its voice and effect (no Python needed later)
"${UP_NVIM:-nvim}" -l "$ROOT/tools/voices.lua" "$ROOT" "$STAGE/voices"

tar -C "$OUT" -czf "$OUT/$NAME.tar.gz" ultraprompt
(cd "$OUT" && shasum -a 256 "$NAME.tar.gz" > "$NAME.tar.gz.sha256")
rm -rf "$STAGE"
echo "$OUT/$NAME.tar.gz ($(du -h "$OUT/$NAME.tar.gz" | cut -f1), $VERSION)"
