# Hyperbolic status

Owner and deployer: the user (local Mac app, GitHub private repo anh-truc-lam-tiostudios/hyperbolic, no App Store). Checkout: ~/TIO Studios/Hyperbolic/intervalwidget. Engineering lead merges to local `main`.

## Last good build
- 06e1327 baseline (menu-bar timer, Notion sync, Notion key removed from source).

## Running on this Mac (2026-12-13)
- App: /Applications/Interval Widget.app (Release build of c0ed264). DB: ~/Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite
- MCP server: LaunchAgent com.tiostudios.interval-mcp, 127.0.0.1:8766 (8765 was taken), token ~/.config/interval-mcp/token
- Tunnel: Cloudflare tunnel "timebox" id 3c321a5c-f673-4c19-ac4f-2f858235cd0e (TIO Studios account), LaunchAgent com.tiostudios.timebox-tunnel, token ~/.config/interval-mcp/tunnel-token, ingress timebox.tiostudios.com -> 127.0.0.1:8766
- Killed a stray `python -m http.server 8765` (running since 2026-11-16, user OK).

- Public MCP: https://timebox.tiostudios.com (CNAME added 2026-12-13 via dashboard). Verified: no auth 401, wrong path 404, path secret and bearer both list 5 tools.
- App renamed Hyperbolic (/Applications/Hyperbolic.app), bundle id unchanged. Icon: Notch Pill (01c751b).

## In flight
- Nothing. Next: user/Jeff click-through of the notch UI (hover, typing, launch at login).

## Decisions
- 2026-12-13 Local DB = raw SQLite (not SwiftData) so the MCP server can read it.
- 2026-12-13 Codenotch code copied under MIT with attribution (THIRD_PARTY_NOTICES.md).
- 2026-12-13 Notion key removed before first commit. GrokBot = any MCP client; remote via Cloudflare tunnel on timebox.tiostudios.com.
- 2026-12-13 1Password "Cloudflare - Global API Key" is rejected by Cloudflare (stale); "Access admin API token" has no DNS scope. Wrangler OAuth can manage tunnels but not DNS.

## Waiting on the user
Revoke Notion key. Update the stale Global API Key in 1Password.
