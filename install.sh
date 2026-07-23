#!/usr/bin/env bash
# Orb installer — clones the repo to ~/.orb and links `orb` onto your PATH.
#   curl -fsSL https://raw.githubusercontent.com/willyd332/Orb/main/install.sh | bash
set -euo pipefail

main() {
  local REPO="https://github.com/willyd332/Orb.git"
  local DEST="${ORB_HOME:-$HOME/.orb}"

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
  local BIN
  if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then
    BIN=/usr/local/bin
  else
    BIN="$HOME/.local/bin"
    mkdir -p "$BIN"
  fi

  # never clobber an existing `orb` that isn't ours (OrbStack ships an `orb` CLI)
  if [[ -e "$BIN/orb" && ! "$BIN/orb" -ef "$DEST/orb" ]]; then
    echo
    echo "⚠  $BIN/orb already exists (OrbStack?). NOT overwriting it."
    echo "   Orb is installed at $DEST — use it via an alias instead."
    echo "   Add to your shell profile:"
    echo "     alias orb-run='$DEST/orb'"
    echo "   Then run: orb-run init"
    exit 0
  fi

  # warn if a different `orb` sits earlier in PATH than $BIN
  local existing
  existing="$(command -v orb 2>/dev/null || true)"
  if [[ -n "$existing" && "$existing" != "$BIN/orb" && ! "$existing" -ef "$DEST/orb" ]]; then
    echo
    echo "⚠  Another 'orb' command exists at: $existing (OrbStack?)"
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
}

main "$@"
