# Hyperbolic cloud

Cloudflare Worker + D1: syncs tasks across laptops and serves the MCP server always-on.
MCP uses the SDK's `WebStandardStreamableHTTPServerTransport`, stateless, JSON responses (no `agents`/Durable Objects needed).

## API (all routes except `/health` need `Authorization: Bearer <HYPERBOLIC_TOKEN>`)

- `GET /health` -> `ok`
- `GET /api/tasks?since=<ISO8601 UTC or empty>` -> `{"tasks":[...],"now":"..."}`: every row (soft-deleted included) the server applied after `since` (server-side `synced_at`, never sent to clients; `now` is read before the query, use it as the next `since`), one response, no pagination. `since=1970-01-01T00:00:00.000Z` returns everything.
- `PUT /api/tasks` `{"tasks":[...]}` (max 500) -> `{"applied":n,"now":"..."}`. A row is written only if it is new or its `updated_at` is strictly greater than the stored one. `updated_at` is stored exactly as sent. An empty or malformed `updated_at` is rejected with 400 (whole request).
- `POST /mcp` (bearer header) or `POST /<token>/mcp` (for connector UIs with no header field). Read tools: `list_tasks`, `day_summary`, `estimate_accuracy`, `get_queue`, `run_sql`; write tools below; each date tool takes optional `tz` (IANA, default `Europe/Madrid`). Soft-deleted rows are hidden. `run_sql` is SELECT-only by a textual guard (D1 has no read-only connection).

### Write tools (MCP)

AIs place tasks into the plan; the notch app picks them up on its next pull (every 60 s, and when the notch opens).

- `add_task(title, minutes=60, planned_start?, tz?)` inserts a queued task. `minutes` is 5..480 and sets both `planned_minutes` and `estimated_minutes`. Without `planned_start` the task flows into the first free gap. With `backlog: true` it is parked in the backlog (`backlog = 1`, still `status = 'queued'`), which `get_queue`, `day_summary` and the notch timeline leave out.
- `move_task(id, planned_start, tz?)` pins a queued task to a new start; a backlog task moves onto the plan.
- `plan_task(id)` moves a backlog task onto the plan, unpinned, so it flows into the first free gap.
- `update_task(id, title?, minutes?)` renames and/or resizes a queued task.
- `delete_task(id)` soft-deletes a queued task (`deleted_at`), which syncs to every laptop.

`planned_start` is ISO8601 with an offset or `HH:mm` (today in `tz`, default `Europe/Madrid`). `title` is trimmed, 1..200 chars.

Rules, enforced by the server:

1. Only queued tasks that are not deleted can change. Done, not done, stopped (`paused`) and running tasks return `finished or running tasks can't be changed`.
2. `planned_start` earlier than now minus 1 minute returns `can't place in the past`.
3. A `planned_start` inside a started task's span snaps to that task's end, rounded up to 5 min. The span of a running task is start to start + `estimated_minutes`; of a finished one, start to start + `actual_seconds`. Snapping cascades through back-to-back tasks, and the result carries a `note` saying where the task went.
4. Every write stamps `updated_at` with server time (or 1 ms past the stored value if that is later), so it wins last-write-wins and every laptop pulls it.

The app enforces the same rules for itself. After every pull and on open it moves pinned queued tasks that sit in the past or on a running or finished block to just after it (rounded up to 5 min), cascading the pins behind them. It never writes a finished or running row. A dragged block can't be dropped before that point either.
- `POST /mcp` (bearer header) or `POST /<token>/mcp` (for connector UIs with no header field). Tools: `list_tasks`, `day_summary`, `estimate_accuracy`, `get_queue`, `run_sql`; each date tool takes optional `tz` (IANA, default `Europe/Madrid`). Soft-deleted rows are hidden. `run_sql` is SELECT-only by a textual guard (D1 has no read-only connection).
- `GET /live` (WebSocket upgrade, bearer header only, no `?token=`) -> 101, or 426 without `Upgrade: websocket`. After any write that changes rows (`PUT /api/tasks` with `applied > 0`; MCP write tools call `notifyChanged(env)` from `src/live.ts`) every socket gets `{"type":"changed","at":"<server now>"}`; the client then pulls with `GET /api/tasks?since=`. The message carries no data. Send `ping` (text) to get `pong`; the app pings every 25 s. One Durable Object `LiveHub` (`idFromName("user")`) holds the sockets with the Hibernation API, so idle connections cost nothing. Pushes are best-effort: clients keep a 60 s poll.

The token is in the URL for the path form, so keep it out of logs and shared screenshots.

## Deploy (run by a human, in this folder)

```sh
npm ci
npx wrangler d1 create hyperbolic                 # copy database_id into wrangler.toml
npx wrangler d1 migrations apply hyperbolic --remote
openssl rand -hex 32 | tee /dev/stderr | npx wrangler secret put HYPERBOLIC_TOKEN   # save the printed token
npx wrangler deploy
```

The first deploy that includes `LiveHub` applies the Durable Object migration `v1` (`new_sqlite_classes`, works on the free plan) from `wrangler.toml` automatically. Never edit or remove that `[[migrations]]` block; add a new tag for future changes.

Custom domain: uncomment `routes` in `wrangler.toml` (timebox.tiostudios.com, zone must be in the TIO Studios account), `npx wrangler deploy` again.
Check: `curl https://<host>/health`, then `curl -H "Authorization: Bearer $TOKEN" "https://<host>/api/tasks?since="`.

## Migrate existing local rows

```sh
HYPERBOLIC_TOKEN=... scripts/push-local.sh https://<host> --dry-run   # counts rows, prints 3, sends nothing
HYPERBOLIC_TOKEN=... scripts/push-local.sh https://<host>
```

Reads the local SQLite with `sqlite3 -readonly` (override path with `INTERVAL_DB`), fills `updated_at` from the latest timestamp on the row, adds `.000` milliseconds, sends 500 rows per request. Needs `sqlite3`, `jq`, `curl`. Safe to rerun: equal `updated_at` is not re-applied.

## Dev

`npm test` (vitest + workerd, local D1, no network), `npm run typecheck`.
