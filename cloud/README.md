# Hyperbolic cloud

Cloudflare Worker + D1: syncs tasks across laptops and serves the MCP server always-on.
MCP uses the SDK's `WebStandardStreamableHTTPServerTransport`, stateless, JSON responses (no `agents`/Durable Objects needed).

## API (all routes except `/health` need `Authorization: Bearer <HYPERBOLIC_TOKEN>`)

- `GET /health` -> `ok`
- `GET /api/tasks?since=<ISO8601 UTC or empty>` -> `{"tasks":[...],"now":"..."}`: every row (soft-deleted included) the server applied after `since` (server-side `synced_at`, never sent to clients; `now` is read before the query, use it as the next `since`), one response, no pagination. `since=1970-01-01T00:00:00.000Z` returns everything.
- `PUT /api/tasks` `{"tasks":[...]}` (max 500) -> `{"applied":n,"now":"..."}`. A row is written only if it is new or its `updated_at` is strictly greater than the stored one. `updated_at` is stored exactly as sent. An empty or malformed `updated_at` is rejected with 400 (whole request).
- `POST /mcp` (bearer header) or `POST /<token>/mcp` (for connector UIs with no header field). Tools: `list_tasks`, `day_summary`, `estimate_accuracy`, `get_queue`, `run_sql`; each date tool takes optional `tz` (IANA, default `Europe/Madrid`). Soft-deleted rows are hidden. `run_sql` is SELECT-only by a textual guard (D1 has no read-only connection).

The token is in the URL for the path form, so keep it out of logs and shared screenshots.

## Deploy (run by a human, in this folder)

```sh
npm ci
npx wrangler d1 create hyperbolic                 # copy database_id into wrangler.toml
npx wrangler d1 migrations apply hyperbolic --remote
openssl rand -hex 32 | tee /dev/stderr | npx wrangler secret put HYPERBOLIC_TOKEN   # save the printed token
npx wrangler deploy
```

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
