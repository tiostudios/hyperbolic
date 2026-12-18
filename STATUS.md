# Hyperbolic status

Owner and deployer: the user (local Mac app, GitHub private repo tiostudios/hyperbolic, no App Store). Checkout: ~/TIO Studios/Hyperbolic/intervalwidget. Engineering lead merges to local `main`.

## Last good build
- 06e1327 baseline (menu-bar timer, Notion sync, Notion key removed from source).

## Live (2026-12-13)
- Cloud: Worker "hyperbolic" (version 783e3424-905a-4d93-a0f0-40c7eee0fd6c from ac466d7 on 2026-12-18, last good; previous a1a6afcd-dc6f-4666-b45c-69a0a1682dc0; D1 migrations 0001-0007; Durable Object LiveHub (migration v1, never edit) serves /live push; MCP has write tools (add/move/update/delete_task on queued tasks, requeue_task on paused/done/not_done)) on custom domain https://timebox.tiostudios.com, D1 "hyperbolic" id 3061b863-f182-4c19-a4a9-16e3196235b4 (WEUR). Secret HYPERBOLIC_TOKEN; local copy ~/.config/hyperbolic/sync-token, also 1Password Alabasta Vault "Hyperbolic sync token". Serves /api/tasks (sync) and /mcp (Grok, any MCP client).
- Retired 2026-12-13: Cloudflare tunnel "timebox" (deleted), local HTTP MCP LaunchAgent (uninstalled). Old MCP token no longer valid.
- Mac: /Applications/Hyperbolic.app (latest main). Claude Code uses the remote MCP (http, user scope).
- Incident 2026-12-13: lead's app reinstalls killed a running task; app didn't restore it, user restarted → duplicate 'running' rows. Fix in feat/redesign (restore/orphan on launch). Rule: never restart the app while a task runs.

## In flight
- Nothing. Session closed 2026-12-13 at 738eafa (main = origin/main = installed /Applications/Hyperbolic.app).

## Next up (not started)
- Jeff QA pass of the notch UI: day timeline (drag, resize bottom border, double-click edit, click-to-add 20 min, ▶︎ start), push-down cascade, plain bar + carved marks counted from the end, sounds settings, sync on a second laptop.
- Known gaps: bar not full after relaunch/adopted run; manager-level restore untested in UI; old builds clear planned_start when editing a pinned task (keep all laptops on the latest build).

## Decisions
- 2026-12-18 Requeue = new queued row, original soft-deleted (its worked time is dropped), paused and not_done only, done never. Trigger: double-click on the timeline, "Pick the next one" list on the review screen, MCP requeue_task. Atomic in the app (transaction) and the Worker (db.batch). Known gap: no dedupe on repeated requeue. Branch requeue-removes-original not deployed yet; the live Worker still has the first requeue.
- 2026-12-13 Local DB = raw SQLite (not SwiftData) so the MCP server can read it.
- 2026-12-13 Codenotch code copied under MIT with attribution (THIRD_PARTY_NOTICES.md).
- 2026-12-13 Notion key removed before first commit. GrokBot = any MCP client; remote via Cloudflare tunnel on timebox.tiostudios.com.
- 2026-12-13 User revoked the old Notion key. Fixed cue volume (raising system volume) dropped by user.
- 2026-12-13 Incident: user opened a stale Debug build via Spotlight (Xcode DerivedData) that shares the live DB. Rule: workers build with `-derivedDataPath` under /private/tmp (not Spotlight-indexed); lead clears ~/Library/Developer/Xcode/DerivedData/intervalwidget-* after merges.
- 2026-12-13 1Password "Cloudflare - Global API Key" is rejected by Cloudflare (stale); "Access admin API token" has no DNS scope. Wrangler OAuth can manage tunnels but not DNS.

## Waiting on the user
Update the stale Global API Key in 1Password.
