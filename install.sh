#!/usr/bin/env bash
# Orb installer — clones the repo to ~/.orb and links `orb` onto your PATH.
#   curl -fsSL https://raw.githubusercontent.com/willyd332/Orb/main/install.sh | bash
set -euo pipefail

REPO="https://github.com/willyd332/Orb.git"
DEST="${ORB_HOME:-$HOME/.orb}"

say() { printf '\033[38;5;39m◉\033[0m %s\n' "$*"; }

command -v git >/dev/null 2>&1 || { echo "ERROR: git is required" >&2; exit 1; }

if [[ -d "$DEST/.git" ]]; then
  say "updating existing install at $DEST"
  git -C "$DEST" pull --ff-only
else
  say "cloning Orb to $DEST"
  git clone --depth 1 "$REPO" "$DEST"
fi
chmod +x "$DEST/orb" "$DEST/backends/"*.sh "$DEST/heartbeat.sh"

# pick a bin dir
if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then
  BIN=/usr/local/bin
else
  BIN="$HOME/.local/bin"
  mkdir -p "$BIN"
fi

# warn if `orb` already resolves elsewhere (OrbStack ships an `orb` CLI)
existing="$(command -v orb 2>/dev/null || true)"
if [[ -n "$existing" && "$existing" != "$BIN/orb" && ! "$existing" -ef "$DEST/orb" ]]; then
  echo
  echo "⚠  An 'orb' command already exists at: $existing (OrbStack?)"
  echo "   This installer links $BIN/orb — whichever comes first in your PATH wins."
  echo "   To keep both, alias this tool instead, e.g.:"
  echo "     alias orb-run='$DEST/orb'"
  echo
fi

ln -sf "$DEST/orb" "$BIN/orb"
say "linked $BIN/orb → $DEST/orb"

case ":$PATH:" in
  *":$BIN:"*) ;;
  *) echo "NOTE: $BIN is not on your PATH — add this to your shell profile:"
     echo "  export PATH=\"$BIN:\$PATH\"" ;;
esac

echo
say "installed. Next step:"
echo "  orb init"
