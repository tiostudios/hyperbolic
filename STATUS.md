# Interval Widget status

Owner and deployer: the user (local Mac app, no remote, no App Store). Engineering lead merges to local `main`.

## Last good build
- 06e1327 baseline (menu-bar timer, Notion sync, Notion key removed from source).

## In flight (2026-12-13)
- feat/local-store (../wt-store): SQLite TaskStore replaces Notion.
- feat/notch-ui (../wt-notch): Codenotch-style side notch (MIT, attributed).
- feat/mcp-server (../wt-mcp): read-only MCP server (stdio + token HTTP) over the DB.
- Icon: design canvas https://claude.ai/artifact/DWPZVRpTmc9zNxoq8u2LW6 (5 color + B&W notch-style options).

## Decisions
- 2026-12-13 Local DB = raw SQLite via system SQLite3 (not SwiftData) so an external MCP server can read it. Schema v1 in TaskStore.swift.
- 2026-12-13 Codenotch code may be copied (MIT) with header attribution + THIRD_PARTY_NOTICES.md.
- 2026-12-13 Notion API key was hardcoded; removed before first commit. User must revoke it at notion.so/my-integrations.

## Waiting on the user
- What "GrokBot" is (xAI API bot, Telegram bot, Grok app?) to pick the connection path.
- Import old Notion data or start empty (default: empty).
- Icon pick.
- Revoke Notion key.
