#!/bin/sh
# Install/refresh the always-on LaunchAgent. Idempotent. `--dry-run` prints actions, changes nothing.
set -eu
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
run() { if [ "$DRY" = 1 ]; then echo "[dry-run] $*"; else "$@"; fi; }

MCP_DIR=$(cd "$(dirname "$0")/.." && pwd)
LABEL=com.tiostudios.interval-mcp
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/interval-mcp.log"
TOKEN_DIR="$HOME/.config/interval-mcp"
TOKEN="$TOKEN_DIR/token"
NODE=$(command -v node) || { echo "node not found" >&2; exit 1; }

if [ ! -s "$TOKEN" ]; then
  echo "token: generating $TOKEN (chmod 600)"
  if [ "$DRY" = 0 ]; then
    umask 077; mkdir -p "$TOKEN_DIR"; openssl rand -hex 32 > "$TOKEN"; chmod 600 "$TOKEN"
  fi
else
  run chmod 600 "$TOKEN"
fi

if [ "$DRY" = 0 ]; then (cd "$MCP_DIR" && npm ci --silent && npm run build --silent); else echo "[dry-run] npm ci && npm run build in $MCP_DIR"; fi

# '|' as sed delimiter; paths here never contain it.
RENDERED=$(sed -e "s|__NODE__|$NODE|" -e "s|__MAIN__|$MCP_DIR/dist/src/main.js|" -e "s|__LOG__|$LOG|g" "$MCP_DIR/launchd/$LABEL.plist.template")
if [ "$DRY" = 1 ]; then echo "[dry-run] would write $PLIST:"; echo "$RENDERED"; else
  mkdir -p "$HOME/Library/LaunchAgents"; printf '%s\n' "$RENDERED" > "$PLIST"; plutil -lint "$PLIST" >/dev/null
fi

run launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
run launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "running on 127.0.0.1:8766. token: cat $TOKEN   logs: $LOG"
