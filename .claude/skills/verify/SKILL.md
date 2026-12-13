---
name: verify
description: Checks that Interval Widget builds and its store and MCP server work. Use before merging to main.
---
# Before merge
1. `xcodebuild -project intervalwidget.xcodeproj -scheme intervalwidget -configuration Debug build -quiet` → exit 0.
2. Store round-trip test (added by feat/local-store; see its README line) → passes.
3. `cd mcp && npm test` → all pass, incl. run_sql rejects writes and HTTP rejects bad token.
4. `grep -rn "ntn_\|secret_" --include=*.swift .` → no output (no Notion keys back in source).

# Live checks (after installing to /Applications)
1. App launches, notch pill appears on the right edge; hover unfolds it.
2. Start a 1-min task, finish it, review "done": row appears in today's list.
3. `sqlite3 -readonly ~/Library/Containers/tioocoo.intervalwidget/Data/Library/Application\ Support/IntervalWidget/intervals.sqlite "select title,status from tasks order by created_at desc limit 1;"` → that task, status done.
