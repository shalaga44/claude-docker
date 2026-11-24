#!/usr/bin/env bash
set -euo pipefail

REPO="shalaga44/claude-docker"
BRANCH="main"
INSTALL_DIR="${CLAUDE_DOCKER_HOME:-$HOME/.local/share/claude-docker}"
BIN_DIR="${CLAUDE_DOCKER_BIN:-$HOME/.local/bin}"
FILES="Dockerfile claude-docker"

if [[ "${1:-}" == "--uninstall" ]]; then
  if [[ -L "$BIN_DIR/claude-docker" ]]; then
    rm "$BIN_DIR/claude-docker"
  fi
  for f in $FILES; do
    rm -f "${INSTALL_DIR:?}/$f"
  done
  rmdir "$INSTALL_DIR" 2>/dev/null || true
  echo "claude-docker removed."
  echo "Left in place: docker image 'claude-code', docker volume 'claude-code-config', and any PATH line in your shell rc."
  echo "Remove them with: docker rmi claude-code && docker volume rm claude-code-config"
  exit 0
fi

SRC_DIR=""
SELF="${BASH_SOURCE[0]:-}"
if [[ -n "$SELF" && -f "$SELF" ]]; then
  d="$(cd -P "$(dirname "$SELF")" && pwd)"
  if [[ -f "$d/Dockerfile" && -f "$d/claude-docker" ]]; then
    SRC_DIR="$d"
  fi
fi

mkdir -p "$INSTALL_DIR" "$BIN_DIR"
INSTALL_DIR="$(cd -P "$INSTALL_DIR" && pwd)"

if [[ -e "$BIN_DIR/claude-docker" && ! -L "$BIN_DIR/claude-docker" ]]; then
  echo "install: $BIN_DIR/claude-docker exists and isn't a symlink — not overwriting it." >&2
  exit 1
fi

for f in $FILES; do
  if [[ -n "$SRC_DIR" ]]; then
    if [[ "$SRC_DIR" != "$INSTALL_DIR" ]]; then
      cp "$SRC_DIR/$f" "$INSTALL_DIR/$f"
    fi
  else
    if ! command -v curl >/dev/null 2>&1; then
      echo "install: curl is required to download files." >&2
      exit 1
    fi
    curl -fsSL "https://raw.githubusercontent.com/$REPO/$BRANCH/$f" -o "$INSTALL_DIR/$f"
  fi
done
chmod +x "$INSTALL_DIR/claude-docker"
ln -sfn "$INSTALL_DIR/claude-docker" "$BIN_DIR/claude-docker"

case ":$PATH:" in
  *":$BIN_DIR:"*) ON_PATH=1 ;;
  *) ON_PATH=0 ;;
esac

if [[ "$ON_PATH" == 0 ]]; then
  LINE="export PATH=\"$BIN_DIR:\$PATH\""
  case "$(basename "${SHELL:-}")" in
    zsh)  RC="$HOME/.zshrc" ;;
    bash) if [[ "$(uname)" == "Darwin" && -f "$HOME/.bash_profile" ]]; then RC="$HOME/.bash_profile"; else RC="$HOME/.bashrc"; fi ;;
    *)    RC="" ;;
  esac
  if [[ -n "$RC" ]]; then
    if ! grep -qsF "$BIN_DIR" "$RC"; then
      printf '\n# added by claude-docker installer\n%s\n' "$LINE" >> "$RC"
      echo "Added $BIN_DIR to PATH in $RC — open a new terminal or run: source $RC"
    fi
  else
    echo "Add this to your shell startup file: $LINE"
  fi
fi

echo "Installed: $BIN_DIR/claude-docker -> $INSTALL_DIR/claude-docker"
command -v docker >/dev/null 2>&1 || echo "Warning: docker not found — install Docker Desktop (or Docker Engine) before running claude-docker."
command -v jq >/dev/null 2>&1 || echo "Warning: jq not found — needed to read deny rules from .claude/settings.json (brew install jq / apt install jq)."
echo "Next: cd into a project and run: claude-docker"
