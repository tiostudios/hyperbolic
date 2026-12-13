---
name: verify
description: Checks that Interval Widget builds and its store and MCP server work. Use before merging to main.
---
# Before merge
1. `xcodebuild -project intervalwidget.xcodeproj -scheme intervalwidget -configuration Debug build -quiet` → exit 0.
2. Store round-trip test (added by feat/local-store; see its README line) → passes.
3. `cd mcp && npm test` → all pass, incl. run_sql rejects writes and HTTP rejects bad token.
4. `grep -rn "ntn_\|secret_" --include=*.swift .` → no output (no Notion keys back in source).

# Live checks (after deploy / install)
1. `curl -s https://timebox.tiostudios.com/health` → ok
2. `curl -s -o /dev/null -w "%{http_code}" https://timebox.tiostudios.com/api/tasks` → 401
3. `curl -s -H "Authorization: Bearer $(cat ~/.config/hyperbolic/sync-token)" "https://timebox.tiostudios.com/api/tasks?since=1970-01-01T00:00:00.000Z"` → JSON with tasks + now
4. MCP: POST tools/list to `https://timebox.tiostudios.com/$(cat ~/.config/hyperbolic/sync-token)/mcp` → 5 tools
5. Hyperbolic menu shows "Sync: OK" after setting the token; a task finished on the Mac appears in check 3 within ~1 min.
6. Never relaunch the app while a task is running (duplicates incident 2026-12-13); after relaunch the running task must resume.
