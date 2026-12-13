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

Two equivalent ways to authenticate, same token:

- Header: `POST http://127.0.0.1:8765/mcp` with `Authorization: Bearer $INTERVAL_MCP_TOKEN`.
- URL: `POST http://127.0.0.1:8765/$INTERVAL_MCP_TOKEN/mcp`, no header needed.

Anything else gets 401 (`/mcp` without a valid bearer) or 404 (any other path). Transport is Streamable HTTP only;
SSE is not offered (deprecated in the MCP SDK, needs session state this stateless server avoids; xAI accepts Streamable HTTP).
It binds `127.0.0.1` only and logs no request paths or tokens, so a tunnel must front it (below).
`.env` is gitignored and not loaded automatically (`set -a; source .env; set +a`).

## Always-on (macOS LaunchAgent)

```sh
sh mcp/scripts/install-agent.sh --dry-run   # preview, changes nothing
sh mcp/scripts/install-agent.sh             # builds, creates token if missing, loads the agent
sh mcp/scripts/uninstall-agent.sh           # add --purge to also delete the token
```

Label `com.tiostudios.interval-mcp`, starts at login, restarts on crash, logs to `~/Library/Logs/interval-mcp.log`.
The token lives in `~/.config/interval-mcp/token` (chmod 600), generated if missing. It is read at start and never written to
the plist or the repo. The plist points at this checkout's `dist/`, so re-run the install script if you move or rebuild from a different path.

## Connect any AI

1. Local (stdio): the client launches `node /ABS/PATH/mcp/dist/src/main.js` itself. No token, no network. See Client configs.
2. Remote (HTTPS): put a Cloudflare Tunnel in front of the local port.

   ```sh
   cloudflared tunnel login
   cloudflared tunnel create interval-mcp
   cloudflared tunnel route dns interval-mcp intervals.example.com
   cloudflared tunnel run --url http://127.0.0.1:8765 interval-mcp
   ```

   Use your own hostname instead of the placeholder `intervals.example.com`. (Quick throwaway test: `cloudflared tunnel --url http://127.0.0.1:8765`.)

3. Pick the form your client supports:

   | Client has | Use |
   |---|---|
   | A header or "authorization" field (xAI API remote MCP, Claude Code, most SDKs) | URL `https://intervals.example.com/mcp` + `Authorization: Bearer <token>` |
   | URL only (grok.com custom connector, claude.ai) | URL `https://intervals.example.com/<token>/mcp` |

   Prefer the header form when you can: URLs end up in browser history, proxy logs and the client's own logs. Treat the URL form as a password.
   Cloudflare sees the path either way, since it terminates TLS.

4. Rotate the token (do this if it leaks):

   ```sh
   openssl rand -hex 32 > ~/.config/interval-mcp/token && chmod 600 ~/.config/interval-mcp/token
   launchctl kickstart -k gui/$(id -u)/com.tiostudios.interval-mcp
   ```

   Then update every client. The old token stops working immediately. Without the LaunchAgent, restart the server with the new `INTERVAL_MCP_TOKEN`.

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
      "url": "https://intervals.example.com/mcp",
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
      "server_url": "https://intervals.example.com/mcp",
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
