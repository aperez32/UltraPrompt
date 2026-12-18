#!/bin/sh
# Install or update ULTRAPROMPT (macOS):
#
#   curl -fsSL https://raw.githubusercontent.com/aperez32/UltraPrompt/master/install.sh | sh
#
# or, from a clone: ./install.sh. Run it again to update.
#
# What it does:
#   1. checks for macOS and Apple's Command Line Tools (git, a C compiler, python3)
#   2. uses your Neovim if it is 0.12 or newer, else downloads Neovim 0.13.0
#      (checksum verified) into the install folder
#   3. clones ULTRAPROMPT into ~/.local/share/ultraprompt/app (or updates it)
#      and builds its third-party pieces (scripts/deps.sh)
#   4. puts an `ultraprompt` command in ~/.local/bin
#   5. runs `ultraprompt doctor`
#
# Uninstall: rm -rf ~/.local/share/ultraprompt ~/.local/bin/ultraprompt
# (your XP, achievements and stats are in ~/.local/state/ultraprompt).
#
# Settings (environment): ULTRAPROMPT_HOME (install folder), ULTRAPROMPT_BIN
# (where the command goes), ULTRAPROMPT_REPO and ULTRAPROMPT_REF (what to
# install), ULTRAPROMPT_NVIM=download (always use the downloaded Neovim).
set -eu

REPO="${ULTRAPROMPT_REPO:-https://github.com/aperez32/UltraPrompt.git}"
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

printf '%sULTRAPROMPT installer%s\n' "$B" "$N"

# ---- 1. the machine ------------------------------------------------------------------

step "Checking this Mac"
[ "$(uname -s)" = Darwin ] || die "ULTRAPROMPT is macOS-only for now."
xcode-select -p >/dev/null 2>&1 || die "Apple's Command Line Tools are needed (git, a C compiler). Install them with: xcode-select --install, then run this again."
for t in git curl cc make unzip python3 shasum; do
  command -v "$t" >/dev/null 2>&1 || die "$t is missing (it comes with the Command Line Tools: xcode-select --install)"
done
ok "macOS $(sw_vers -productVersion 2>/dev/null || echo '?'), Command Line Tools"

# ---- 2. Neovim -----------------------------------------------------------------------

step "Neovim"
NVIM=""
nvim_ok() { "$1" --headless -u NONE -c 'if has("nvim-0.12") | qall | else | cquit | endif' >/dev/null 2>&1; }
if [ "${ULTRAPROMPT_NVIM:-}" != download ] && command -v nvim >/dev/null 2>&1 && nvim_ok nvim; then
  NVIM="$(command -v nvim)"
  ok "using yours: $("$NVIM" --version | head -1) ($NVIM)"
else
  case "$(uname -m)" in
    arm64) ARCH=arm64; SHA=$NVIM_SHA_arm64 ;;
    x86_64) ARCH=x86_64; SHA=$NVIM_SHA_x86_64 ;;
    *) die "unsupported CPU: $(uname -m)" ;;
  esac
  NVIM_DIR="$HOME_DIR/nvim-$NVIM_VERSION"
  NVIM="$NVIM_DIR/bin/nvim"
  if [ -x "$NVIM" ] && nvim_ok "$NVIM"; then
    ok "Neovim $NVIM_VERSION (installed earlier)"
  else
    note "no Neovim 0.12+ found: downloading Neovim $NVIM_VERSION ($ARCH)"
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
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

APP="$HOME_DIR/app"
step "ULTRAPROMPT"
mkdir -p "$HOME_DIR"
if [ -d "$APP/.git" ]; then
  git -C "$APP" fetch -q --depth 1 origin "$REF"
  git -C "$APP" reset -q --hard FETCH_HEAD
  ok "updated to $(git -C "$APP" log -1 --format='%h %s' | cut -c1-70)"
else
  rm -rf "$APP"
  git clone -q --depth 1 --branch "$REF" "$REPO" "$APP"
  ok "installed $(git -C "$APP" log -1 --format='%h %s' | cut -c1-70)"
fi
note "building the third-party pieces (the first time takes a few minutes)…"
"$APP/scripts/deps.sh" >"$HOME_DIR/deps.log" 2>&1 || die "scripts/deps.sh failed; see $HOME_DIR/deps.log"
ok "built (log: $HOME_DIR/deps.log)"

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
UP_NVIM="\${UP_NVIM:-$NVIM}" exec "$APP/bin/ultraprompt" "\$@"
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
printf '\n%sDone.%s Try %sultraprompt --demo%s (free, fake agents), then %sultraprompt%s and Alt-n.\n' "$B" "$N" "$B" "$N" "$B" "$N"
printf '%sRun %sultraprompt doctor%s%s in your terminal once to test the Alt key.%s\n' "$D" "$B" "$N" "$D" "$N"
