#!/bin/zsh
# Links mod/codex-sidebar into ~/.claude/mods, where the Claude desktop app loads it.
set -euo pipefail
cd "$(dirname "$0")"

SRC="$(pwd)/mod/codex-sidebar"
DEST="$HOME/.claude/mods/codex-sidebar"
mkdir -p "$HOME/.claude/mods"

if [[ -L "$DEST" && "$(readlink "$DEST")" == "$SRC" ]]; then
  echo "Already linked: $DEST -> $SRC"
  exit 0
fi
if [[ -e "$DEST" || -L "$DEST" ]]; then
  echo "$DEST already exists. Move it aside first, then run this again." >&2
  exit 1
fi

ln -s "$SRC" "$DEST"
echo "Linked $DEST -> $SRC"
echo "Open a new Claude Code session in the Claude desktop app to load it."
