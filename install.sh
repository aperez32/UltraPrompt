#!/bin/sh
# Install or update ULTRAPROMPT (macOS):
#
#   curl -fsSL https://raw.githubusercontent.com/aperez32/UltraPrompt/master/install.sh | sh
#
# or, from a clone: ./install.sh. Run it again to update.
#
# What it does:
#   1. checks for macOS
#   2. uses your Neovim if it is 0.12 or newer, else downloads Neovim 0.13.0
#      (checksum verified) into the install folder
#   3. downloads the prebuilt ULTRAPROMPT for your Mac from the latest GitHub
#      release (a few MB, checksum verified) into
#      ~/.local/share/ultraprompt/versions/<version>; `app` points at it
#   4. puts an `ultraprompt` command in ~/.local/bin
#   5. runs `ultraprompt doctor`
#
# Nothing to compile. Building from source instead (ULTRAPROMPT_FROM_SOURCE=1,
# or when there is no release yet) needs Apple's Command Line Tools.
#
# Uninstall: rm -rf ~/.local/share/ultraprompt ~/.local/bin/ultraprompt
# (your XP, achievements and stats are in ~/.local/state/ultraprompt).
#
# Settings (environment): ULTRAPROMPT_VERSION (a release tag, default the
# latest), ULTRAPROMPT_HOME (install folder), ULTRAPROMPT_BIN (where the
# command goes), ULTRAPROMPT_NVIM=download (always use the downloaded Neovim),
# ULTRAPROMPT_FROM_SOURCE=1 with ULTRAPROMPT_REPO / ULTRAPROMPT_REF (what to build).
set -eu

SLUG=aperez32/UltraPrompt
VERSION="${ULTRAPROMPT_VERSION:-latest}"
FROM_SOURCE="${ULTRAPROMPT_FROM_SOURCE:-}"
REPO="${ULTRAPROMPT_REPO:-https://github.com/$SLUG.git}"
REF="${ULTRAPROMPT_REF:-master}"
HOME_DIR="${ULTRAPROMPT_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/ultraprompt}"
BIN_DIR="${ULTRAPROMPT_BIN:-$HOME/.local/bin}"
NVIM_VERSION=0.13.0
NVIM_SHA_arm64=e7370c530d093f0e3091fb49a0251f541bfa2dcadc09f39acc78521e0f011c47
NVIM_SHA_x86_64=3762e9267659514fd361f3bed754be47ac28b416c4fa83098c88ff2a286eee79

if [ -t 1 ]; then B=$(printf '\033[1m'); G=$(printf '\033[32m'); Y=$(printf '\033[33m'); R=$(printf '\033[31m'); D=$(printf '\033[2m'); N=$(printf '\033[0m')
else B=; G=; Y=; R=; D=; N=; fi
step() { printf '%s==>%s %s\n' "$B" "$N" "$1"; }
ok() { printf '    %s✓%s %s\n' "$G" "$N" "$1"; }
note() { printf '    %s%s%s\n' "$D" "$1" "$N"; }
die() { printf '%s✗ %s%s\n' "$R" "$1" "$N" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

printf '%sULTRAPROMPT installer%s\n' "$B" "$N"

# ---- 1. the machine ------------------------------------------------------------------

step "Checking this Mac"
[ "$(uname -s)" = Darwin ] || die "ULTRAPROMPT is macOS-only for now."
case "$(uname -m)" in
  arm64) ARCH=arm64 ;;
  x86_64) ARCH=x86_64 ;;
  *) die "unsupported CPU: $(uname -m)" ;;
esac
for t in curl tar shasum; do command -v "$t" >/dev/null 2>&1 || die "$t is missing"; done
ok "macOS $(sw_vers -productVersion 2>/dev/null || echo '?') on $ARCH"

# ---- 2. Neovim -----------------------------------------------------------------------

step "Neovim"
NVIM=""
nvim_ok() { "$1" --headless -u NONE -c 'if has("nvim-0.12") | qall | else | cquit | endif' >/dev/null 2>&1; }
if [ "${ULTRAPROMPT_NVIM:-}" != download ] && command -v nvim >/dev/null 2>&1 && nvim_ok nvim; then
  NVIM="$(command -v nvim)"
  ok "using yours: $("$NVIM" --version | head -1) ($NVIM)"
else
  if [ "$ARCH" = arm64 ]; then SHA=$NVIM_SHA_arm64; else SHA=$NVIM_SHA_x86_64; fi
  NVIM_DIR="$HOME_DIR/nvim-$NVIM_VERSION"
  NVIM="$NVIM_DIR/bin/nvim"
  if [ -x "$NVIM" ] && nvim_ok "$NVIM"; then
    ok "Neovim $NVIM_VERSION (installed earlier)"
  else
    note "no Neovim 0.12+ found: downloading Neovim $NVIM_VERSION ($ARCH)"
    curl -fsSL -o "$TMP/nvim.tar.gz" "https://github.com/neovim/neovim/releases/download/v$NVIM_VERSION/nvim-macos-$ARCH.tar.gz"
    echo "$SHA  $TMP/nvim.tar.gz" | shasum -a 256 -c - >/dev/null 2>&1 || die "Neovim download failed its checksum; not using it"
    tar -xzf "$TMP/nvim.tar.gz" -C "$TMP"
    rm -rf "$NVIM_DIR"
    mkdir -p "$HOME_DIR"
    mv "$TMP/nvim-macos-$ARCH" "$NVIM_DIR"
    nvim_ok "$NVIM" || die "the downloaded Neovim does not start"
    ok "Neovim $NVIM_VERSION in $NVIM_DIR (checksum verified)"
  fi
fi

# ---- 3. the app ----------------------------------------------------------------------

step "ULTRAPROMPT"
mkdir -p "$HOME_DIR/versions"
ASSET="ultraprompt-darwin-$ARCH.tar.gz"
if [ "$VERSION" = latest ]; then URL="https://github.com/$SLUG/releases/latest/download"
else URL="https://github.com/$SLUG/releases/download/$VERSION"; fi
URL="${ULTRAPROMPT_URL:-$URL}" # testing: where the packages are (file:// works)

INSTALLED=""
if [ -z "$FROM_SOURCE" ]; then
  if curl -fsSL -o "$TMP/$ASSET" "$URL/$ASSET" && curl -fsSL -o "$TMP/SHA256SUMS" "$URL/SHA256SUMS"; then
    (cd "$TMP" && grep " $ASSET\$" SHA256SUMS | shasum -a 256 -c - >/dev/null 2>&1) || die "the download failed its checksum; not installing it"
    mkdir -p "$TMP/pkg"
    tar -xzf "$TMP/$ASSET" -C "$TMP/pkg"
    V="$(cat "$TMP/pkg/ultraprompt/VERSION")"
    rm -rf "$HOME_DIR/versions/$V"
    mv "$TMP/pkg/ultraprompt" "$HOME_DIR/versions/$V"
    INSTALLED="$V"
    ok "ULTRAPROMPT $V, prebuilt for $ARCH (checksum verified)"
  else
    note "no prebuilt release found at $URL: building from source instead"
    FROM_SOURCE=1
  fi
fi

if [ -n "$FROM_SOURCE" ]; then
  xcode-select -p >/dev/null 2>&1 || die "building from source needs Apple's Command Line Tools: xcode-select --install, then run this again."
  for t in git cc make unzip python3; do
    command -v "$t" >/dev/null 2>&1 || die "$t is missing (it comes with the Command Line Tools: xcode-select --install)"
  done
  SRC="$HOME_DIR/versions/source"
  if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch -q --depth 1 origin "$REF"
    git -C "$SRC" reset -q --hard FETCH_HEAD
  else
    rm -rf "$SRC"
    git clone -q --depth 1 --branch "$REF" "$REPO" "$SRC"
  fi
  note "building the third-party pieces (the first time takes a few minutes)…"
  "$SRC/scripts/deps.sh" >"$HOME_DIR/deps.log" 2>&1 || die "scripts/deps.sh failed; see $HOME_DIR/deps.log"
  INSTALLED=source
  ok "built from source: $(git -C "$SRC" log -1 --format='%h %s' | cut -c1-70)"
fi

# app -> the version just installed (an older install had app as a folder: ours to replace)
if [ -e "$HOME_DIR/app" ] && [ ! -L "$HOME_DIR/app" ]; then rm -rf "$HOME_DIR/app"; fi
ln -sfn "versions/$INSTALLED" "$HOME_DIR/app"
# keep this version and the one before it
for old in $(ls -t "$HOME_DIR/versions" | grep -v "^source\$" | grep -v "^$INSTALLED\$" | tail -n +2); do
  rm -rf "$HOME_DIR/versions/$old"
done

# ---- 4. the command ------------------------------------------------------------------

step "The ultraprompt command"
mkdir -p "$BIN_DIR"
CMD="$BIN_DIR/ultraprompt"
if [ -e "$CMD" ] && ! grep -q 'ULTRAPROMPT installer' "$CMD" 2>/dev/null; then
  die "$CMD already exists and isn't ours; move it away and run this again"
fi
cat >"$CMD" <<EOF
#!/bin/sh
# Made by the ULTRAPROMPT installer; it rewrites this file when you update.
# (ultraprompt update re-runs the installer for these same folders.)
export ULTRAPROMPT_HOME="\${ULTRAPROMPT_HOME:-$HOME_DIR}" ULTRAPROMPT_BIN="\${ULTRAPROMPT_BIN:-$BIN_DIR}"
UP_NVIM="\${UP_NVIM:-$NVIM}" exec "$HOME_DIR/app/bin/ultraprompt" "\$@"
EOF
chmod +x "$CMD"
ok "$CMD"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) printf '    %s!%s %s is not on your PATH. Add it:\n' "$Y" "$N" "$BIN_DIR"
     note "echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.zshrc && exec zsh" ;;
esac

# ---- 5. check ------------------------------------------------------------------------

step "Checking everything"
"$CMD" doctor --no-keys || true
printf '\n%sDone.%s Try %sultraprompt --demo%s (free, fake agents), then %sultraprompt%s.\n' "$B" "$N" "$B" "$N" "$B" "$N"
printf '%sRun %sultraprompt doctor%s%s in your terminal once to test the Alt key.%s\n' "$D" "$B" "$N" "$D" "$N"
