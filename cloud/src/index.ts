import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import { STATUSES, createServer } from "./tools";
import { type LiveHub, live, notifyChanged } from "./live";

export { LiveHub } from "./live";

export interface Env { DB: D1Database; HYPERBOLIC_TOKEN: string; LIVE: DurableObjectNamespace<LiveHub> }

const MAX_ROWS = 500;
const MAX_BODY = 2_000_000;
const TS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?Z$/;
const enc = new TextEncoder();

// Hash both sides so the compare is constant-time and length-independent.
async function same(a: string, b: string) {
  const [x, y] = await Promise.all([a, b].map((v) => crypto.subtle.digest("SHA-256", enc.encode(v))));
  return (crypto.subtle as unknown as { timingSafeEqual(a: ArrayBuffer, b: ArrayBuffer): boolean }).timingSafeEqual(x, y);
}

const json = (v: unknown, status = 200) => Response.json(v, { status });
const bad = (error: string) => json({ error }, 400);
const unauthorized = () => new Response("unauthorized", { status: 401, headers: { "WWW-Authenticate": "Bearer" } });

type Task = {
  id: string; title: string; estimated_minutes: number; actual_seconds: number; status: string; comments: string;
  created_at: string; started_at: string | null; finished_at: string | null; deleted_at: string | null; updated_at: string;
  check_in_minutes: number | null; planned_start: string | null; planned_minutes: number | null;
};

/** Returns the validated row or an error string. Never trusts extra fields: only known columns are copied. */
function parseTask(r: any): Task | string {
  if (!r || typeof r !== "object") return "task must be an object";
  const str = (k: string, max: number) => typeof r[k] === "string" && r[k].length <= max;
  const int = (k: string) => Number.isInteger(r[k]) && r[k] >= 0 && r[k] <= 1e9;
  const ts = (k: string) => typeof r[k] === "string" && TS.test(r[k]);
  const optTs = (k: string) => r[k] == null || ts(k);
  if (!str("id", 100) || !r.id) return "bad id";
  if (!str("title", 2000)) return `bad title for ${r.id}`;
  if (!int("estimated_minutes")) return `bad estimated_minutes for ${r.id}`;
  if (!int("actual_seconds")) return `bad actual_seconds for ${r.id}`;
  if (!STATUSES.includes(r.status)) return `bad status for ${r.id}`;
  if (!str("comments", 100_000)) return `bad comments for ${r.id}`;
  if (!ts("created_at") || !ts("updated_at")) return `bad created_at/updated_at for ${r.id}`;
  if (!optTs("started_at") || !optTs("finished_at") || !optTs("deleted_at")) return `bad started_at/finished_at/deleted_at for ${r.id}`;
  if (!optTs("planned_start")) return `bad planned_start for ${r.id}`;
  if (r.check_in_minutes != null && !(Number.isInteger(r.check_in_minutes) && r.check_in_minutes >= 1 && r.check_in_minutes <= 120)) return `bad check_in_minutes for ${r.id}`;
  if (r.planned_minutes != null && !(Number.isInteger(r.planned_minutes) && r.planned_minutes >= 1 && r.planned_minutes <= 1440)) return `bad planned_minutes for ${r.id}`;
  return {
    id: r.id, title: r.title, estimated_minutes: r.estimated_minutes, actual_seconds: r.actual_seconds, status: r.status, comments: r.comments,
    created_at: r.created_at, started_at: r.started_at ?? null, finished_at: r.finished_at ?? null, deleted_at: r.deleted_at ?? null, updated_at: r.updated_at,
    check_in_minutes: r.check_in_minutes ?? null, planned_start: r.planned_start ?? null, planned_minutes: r.planned_minutes ?? null,
  };
}

// synced_at is a server cursor and is never sent to clients.
const CLIENT_COLS = "id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at,finished_at,deleted_at,updated_at,check_in_minutes,planned_start,planned_minutes";

const UPSERT = `INSERT INTO tasks (${CLIENT_COLS},synced_at)
  VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,strftime('%Y-%m-%dT%H:%M:%fZ','now'))
  ON CONFLICT(id) DO UPDATE SET title=excluded.title, estimated_minutes=excluded.estimated_minutes, actual_seconds=excluded.actual_seconds,
    status=excluded.status, comments=excluded.comments, created_at=excluded.created_at, started_at=excluded.started_at,
    finished_at=excluded.finished_at, deleted_at=excluded.deleted_at, updated_at=excluded.updated_at,
    check_in_minutes=excluded.check_in_minutes, planned_start=excluded.planned_start, planned_minutes=excluded.planned_minutes, synced_at=excluded.synced_at
  WHERE excluded.updated_at > tasks.updated_at`;

async function putTasks(req: Request, env: Env) {
  const text = await req.text();
  if (text.length > MAX_BODY) return bad("body too large");
  let body: any;
  try { body = JSON.parse(text); } catch { return bad("invalid JSON"); }
  if (!body || !Array.isArray(body.tasks)) return bad("expected {\"tasks\": [...]}");
  if (body.tasks.length > MAX_ROWS) return bad(`max ${MAX_ROWS} rows`);
  const rows: Task[] = [];
  for (const r of body.tasks) {
    const t = parseTask(r);
    if (typeof t === "string") return bad(t);
    rows.push(t);
  }
  const results = rows.length
    ? await env.DB.batch(rows.map((t) => env.DB.prepare(UPSERT).bind(t.id, t.title, t.estimated_minutes, t.actual_seconds, t.status, t.comments, t.created_at, t.started_at, t.finished_at, t.deleted_at, t.updated_at, t.check_in_minutes, t.planned_start, t.planned_minutes)))
    : [];
  const applied = results.reduce((n, r) => n + (r.meta.changes > 0 ? 1 : 0), 0);
  if (applied) await notifyChanged(env);
  return json({ applied, now: new Date().toISOString() });
}

async function getTasks(url: URL, env: Env) {
  const since = url.searchParams.get("since") ?? "";
  if (since && !TS.test(since)) return bad("since must be ISO8601 UTC");
  // `now` is read before the query so a write landing mid-query is still after the client's next cursor.
  const now = new Date().toISOString();
  const { results } = await env.DB.prepare(`SELECT ${CLIENT_COLS} FROM tasks WHERE synced_at > ? ORDER BY synced_at`).bind(since).all();
  return json({ tasks: results, now });
}

async function mcp(req: Request, env: Env) {
  // Stateless: a fresh server+transport per request, nothing to leak between callers.
  const server = createServer(env.DB, () => notifyChanged(env));
  const transport = new WebStandardStreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  await server.connect(transport);
  return transport.handleRequest(req);
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    const path = url.pathname; // not decoded: the token is hex/base64url, so a raw compare is exact
    if (path === "/health") return new Response("ok");
    if (!env.HYPERBOLIC_TOKEN) return new Response("server misconfigured", { status: 500 });
    // Token as path segment (/<token>/mcp) is for connector UIs with no header field. Never log req.url.
    const pathAuth = path.length > 5 && path.endsWith("/mcp") && path.startsWith("/");
    const bearer = req.headers.get("authorization") ?? "";
    const headerOk = bearer.startsWith("Bearer ") && (await same(bearer.slice(7), env.HYPERBOLIC_TOKEN));
    const pathOk = pathAuth && path !== "/mcp" && (await same(path.slice(1, -4), env.HYPERBOLIC_TOKEN));
    if (!headerOk && !pathOk) return unauthorized();
    try {
      if (path === "/api/tasks" && req.method === "GET") return await getTasks(url, env);
      if (path === "/api/tasks" && req.method === "PUT") return await putTasks(req, env);
      if (path === "/live" && headerOk) return await live(req, env);
      if (path.endsWith("/mcp") && (path === "/mcp" ? headerOk : pathOk)) return await mcp(req, env);
    } catch {
      return json({ error: "internal error" }, 500);
    }
    return new Response("not found", { status: 404 });
  },
};
