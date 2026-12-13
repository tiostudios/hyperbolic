import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";

const ROW_CAP = 500;
export const STATUSES = ["queued", "running", "paused", "done", "not_done"] as const;
const DEFAULT_TZ = "Europe/Madrid";
// A task's moment: when it finished, else started, else was created.
const WHEN = "COALESCE(finished_at, started_at, created_at)";
// The original plan; rows from before planned_minutes existed fall back to the timebox.
const PLANNED = "COALESCE(planned_minutes, estimated_minutes)";
const COLS = "id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at";
// Every query goes through this CTE so soft-deleted rows never surface.
const LIVE = "tasks AS (SELECT * FROM main.tasks WHERE deleted_at IS NULL)";

/** Offset (ms) of `tz` from UTC at instant `ms`. Throws RangeError on a bad tz. */
function tzOffset(ms: number, tz: string) {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" })
      .formatToParts(new Date(ms)).map((x) => [x.type, +x.value]),
  );
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(ms / 1000) * 1000;
}

/** UTC ISO instant of local midnight at the start of `date` (YYYY-MM-DD) in `tz`, shifted by `plus` days. */
export function dayEdge(date: string, tz: string, plus = 0) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date);
  if (!m) throw new Error(`bad date "${date}", expected YYYY-MM-DD`);
  const guess = Date.UTC(+m[1], +m[2] - 1, +m[3] + plus);
  let t = guess - tzOffset(guess, tz);
  t = guess - tzOffset(t, tz); // re-check across a DST change
  return new Date(t).toISOString();
}

const today = (tz: string) => new Intl.DateTimeFormat("en-CA", { timeZone: tz }).format(new Date());
const addDays = (d: string, n: number) => new Date(Date.parse(d + "T00:00:00Z") + n * 864e5).toISOString().slice(0, 10);

type Row = Record<string, unknown>;
const all = async (db: D1Database, sql: string, ...args: unknown[]) =>
  (await db.prepare(`WITH ${LIVE} ${sql}`).bind(...args).all<Row>()).results;

export async function listTasks(db: D1Database, a: { from?: string; to?: string; status?: string; search?: string; limit?: number; tz?: string }) {
  const tz = a.tz ?? DEFAULT_TZ;
  const where = ["1=1"];
  const args: unknown[] = [];
  if (a.from) { where.push(`julianday(${WHEN}) >= julianday(?)`); args.push(dayEdge(a.from, tz)); }
  if (a.to) { where.push(`julianday(${WHEN}) < julianday(?)`); args.push(dayEdge(a.to, tz, 1)); }
  if (a.status) { where.push("status = ?"); args.push(a.status); }
  if (a.search) { where.push("(title LIKE ? ESCAPE '\\' OR comments LIKE ? ESCAPE '\\')"); const p = `%${a.search.replace(/[\\%_]/g, "\\$&")}%`; args.push(p, p); }
  args.push(Math.min(a.limit ?? 50, ROW_CAP));
  return all(db, `SELECT ${COLS} FROM tasks WHERE ${where.join(" AND ")} ORDER BY ${WHEN} DESC LIMIT ?`, ...args);
}

export async function daySummary(db: D1Database, date: string, tz?: string) {
  const tasks = (await listTasks(db, { from: date, to: date, limit: ROW_CAP, tz })) as { status: string; actual_seconds: number }[];
  const secs = tasks.reduce((s, t) => s + t.actual_seconds, 0);
  return {
    date,
    total_focus_minutes: Math.round(secs / 6) / 10,
    done: tasks.filter((t) => t.status === "done").length,
    not_done: tasks.filter((t) => t.status === "not_done").length,
    tasks,
  };
}

export async function estimateAccuracy(db: D1Database, from?: string, to?: string, tz = DEFAULT_TZ) {
  const end = to ?? today(tz);
  const start = from ?? addDays(end, -6);
  const rows = (await all(db,
    `SELECT id, title, ${PLANNED} AS planned_minutes, estimated_minutes, actual_seconds FROM tasks
     WHERE status = 'done' AND ${PLANNED} > 0
       AND julianday(${WHEN}) >= julianday(?) AND julianday(${WHEN}) < julianday(?) ORDER BY ${WHEN}`,
    dayEdge(start, tz), dayEdge(end, tz, 1))) as { id: string; title: string; planned_minutes: number; estimated_minutes: number; actual_seconds: number }[];
  const tasks = rows.map((r) => ({
    ...r,
    extended_minutes: r.estimated_minutes - r.planned_minutes,
    actual_minutes: Math.round(r.actual_seconds / 6) / 10,
    ratio: Math.round((r.actual_seconds / 60 / r.planned_minutes) * 100) / 100,
  }));
  const mean = tasks.length ? tasks.reduce((s, t) => s + t.ratio, 0) / tasks.length : null;
  return { from: start, to: end, count: tasks.length, mean_ratio: mean === null ? null : Math.round(mean * 100) / 100, note: "ratio = actual / planned (the original plan, before any +30); above 1 means it took longer than planned", tasks };
}

export const getQueue = (db: D1Database) =>
  all(db, `SELECT ${COLS} FROM tasks WHERE status IN ('running','paused','queued')
    ORDER BY CASE status WHEN 'running' THEN 0 WHEN 'paused' THEN 1 ELSE 2 END, created_at`);

const FORBIDDEN = /\b(attach|detach|pragma|insert|update|delete|drop|alter|create|replace|vacuum|reindex)\b|load_extension|\bmain\s*\.|\btemp\s*\.|sqlite_|d1_|pragma_/i;

/** D1 has no read-only connection, so the guard is textual and deliberately strict (false rejects are fine). */
export async function runSql(db: D1Database, sql: string) {
  const q = sql.trim().replace(/;\s*$/, "");
  const m = /^(select|with)\b(\s+recursive\b)?/i.exec(q);
  if (!m) throw new Error("only SELECT statements are allowed");
  if (q.includes(";")) throw new Error("single statement only");
  if (FORBIDDEN.test(q)) throw new Error("query uses a forbidden keyword or table; query only the `tasks` table with SELECT");
  // The CTE named `tasks` shadows the real table, so bare `tasks` hides soft-deleted rows.
  const full = m[1].toLowerCase() === "with"
    ? `WITH${m[2] ?? ""} ${LIVE}, ${q.slice(m[0].length).trimStart()}`
    : `WITH ${LIVE} ${q}`;
  // shortcut: rows are capped after D1 returns them, so a huge result still costs a full fetch; wrap in LIMIT if that bites.
  const rows = (await db.prepare(full).all<Row>()).results;
  return { rows: rows.slice(0, ROW_CAP), truncated: rows.length > ROW_CAP };
}

const out = (v: unknown) => ({ content: [{ type: "text" as const, text: JSON.stringify(v, null, 2) }] });
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).describe("YYYY-MM-DD, local time in tz");
const tz = z.string().optional().describe(`IANA time zone for local days, default ${DEFAULT_TZ}`);
const safe = (f: () => Promise<unknown>) => f().then(out, (e) => ({ ...out({ error: (e as Error).message }), isError: true }));

export function createServer(db: D1Database) {
  const s = new McpServer({ name: "hyperbolic-mcp", version: "0.1.0" });
  const ro = { readOnlyHint: true };
  s.registerTool("list_tasks", {
    description: "List timeboxed tasks, newest first. A task's date is its finish time, else start time, else creation time (local days).",
    inputSchema: { from: date.optional(), to: date.optional(), status: z.enum(STATUSES).optional(), search: z.string().optional().describe("matches title or comments"), limit: z.number().int().min(1).max(ROW_CAP).optional(), tz },
    annotations: ro,
  }, (a) => safe(() => listTasks(db, a)));
  s.registerTool("day_summary", {
    description: "Summary of one local day: total focus minutes, done/not_done counts, and the tasks.",
    inputSchema: { date, tz }, annotations: ro,
  }, (a) => safe(() => daySummary(db, a.date, a.tz)));
  s.registerTool("estimate_accuracy", {
    description: "Planned vs actual for finished tasks in a range (default last 7 days) with mean actual/planned ratio. extended_minutes is how much the timebox grew past the plan.",
    inputSchema: { from: date.optional(), to: date.optional(), tz }, annotations: ro,
  }, (a) => safe(() => estimateAccuracy(db, a.from, a.to, a.tz)));
  s.registerTool("get_queue", {
    description: "Running, paused and queued tasks, in that order, oldest first.",
    inputSchema: {}, annotations: ro,
  }, () => safe(() => getQueue(db)));
  s.registerTool("run_sql", {
    description: `Read-only SELECT against table tasks(id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at). Single statement, max ${ROW_CAP} rows. Timestamps are ISO8601 UTC. planned_minutes is the original plan (null on old rows); estimated_minutes is the final timebox incl. extensions.`,
    inputSchema: { sql: z.string() }, annotations: ro,
  }, (a) => safe(() => runSql(db, a.sql)));
  return s;
}
