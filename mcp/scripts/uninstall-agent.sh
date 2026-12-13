#!/bin/sh
# Stop and remove the LaunchAgent. Keeps the token unless `--purge`. `--dry-run` changes nothing.
set -eu
DRY=0; PURGE=0
for a in "$@"; do case $a in --dry-run) DRY=1;; --purge) PURGE=1;; esac; done
run() { if [ "$DRY" = 1 ]; then echo "[dry-run] $*"; else "$@"; fi; }
LABEL=com.tiostudios.interval-mcp
run launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
run rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
[ "$PURGE" = 1 ] && run rm -f "$HOME/.config/interval-mcp/token"
echo "removed $LABEL"
