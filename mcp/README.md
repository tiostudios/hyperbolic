# interval-mcp

Read-only MCP server so an AI bot can query the Interval Widget timeboxing database.
It never writes: the SQLite file is opened `readonly` and `run_sql` only accepts `SELECT`.

## Install

```sh
cd mcp
npm install
npm run build
```

Needs Node 20+. The DB path defaults to
`~/Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite`.
Override with `INTERVAL_DB=/path/to/intervals.sqlite`. The file must already exist (the app creates it).

## Tools

| Tool | Does |
|---|---|
| `list_tasks` | Filter by `from`/`to` (YYYY-MM-DD), `status`, `search` (title/comments), `limit` |
| `day_summary` | One local day: total focus minutes, done/not_done counts, tasks |
| `estimate_accuracy` | Done tasks in a range (default last 7 days): estimate vs actual, mean actual/estimate ratio |
| `get_queue` | Running, paused, queued tasks |
| `run_sql` | Single `SELECT`/`WITH` statement, max 500 rows |

Days are local time. A task belongs to the day of its finish time, else start time, else creation time.
Soft-deleted rows (`deleted_at` set) never appear; `run_sql` queries a view that hides them (so `main.tasks` is rejected).

## Run over stdio (local clients)

```sh
node dist/src/main.js
```

## Run over HTTP (remote clients)

```sh
export INTERVAL_MCP_TOKEN=$(openssl rand -hex 32)   # required, server refuses to start without it
INTERVAL_MCP_PORT=8765 node dist/src/main.js --http  # port defaults to 8765
```

Endpoint: `http://127.0.0.1:8765/mcp`, `Authorization: Bearer $INTERVAL_MCP_TOKEN` on every request.
It binds `127.0.0.1` only. A cloud bot (for example xAI's remote MCP tool) cannot reach localhost, so you
need a tunnel such as `cloudflared tunnel --url http://127.0.0.1:8765`. This repo does not set one up.
Anyone with the tunnel URL and token can read your task history, so keep the token secret and rotate it if leaked.
See `.env.example`; `.env` is gitignored and is not loaded automatically (`set -a; source .env; set +a`).

## Client configs

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "interval": {
      "command": "node",
      "args": ["/ABSOLUTE/PATH/TO/mcp/dist/src/main.js"]
    }
  }
}
```

Generic MCP client over stdio (Claude Code, Grok CLI, others; the key names vary by client):

```json
{
  "mcpServers": {
    "interval": {
      "command": "node",
      "args": ["/ABSOLUTE/PATH/TO/mcp/dist/src/main.js"],
      "env": { "INTERVAL_DB": "/optional/override.sqlite" }
    }
  }
}
```

Generic MCP client over HTTP:

```json
{
  "mcpServers": {
    "interval": {
      "type": "http",
      "url": "https://YOUR-TUNNEL.example.com/mcp",
      "headers": { "Authorization": "Bearer YOUR_TOKEN" }
    }
  }
}
```

xAI API remote MCP tool (verify against current xAI docs, this shape is from memory):

```json
{
  "model": "grok-4",
  "input": "What did I work on today?",
  "tools": [
    {
      "type": "mcp",
      "server_url": "https://YOUR-TUNNEL.example.com/mcp",
      "server_label": "interval",
      "authorization": "Bearer YOUR_TOKEN"
    }
  ]
}
```

## Test

```sh
npm test
```
