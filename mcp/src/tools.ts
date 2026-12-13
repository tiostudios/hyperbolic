import Database from "better-sqlite3";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { homedir } from "node:os";
import { join } from "node:path";

export const DEFAULT_DB = join(homedir(), "Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite");
const ROW_CAP = 500;
const STATUSES = ["queued", "running", "paused", "done", "not_done"] as const;

export function openDb(path = process.env.INTERVAL_DB || DEFAULT_DB) {
  const db = new Database(path, { readonly: true, fileMustExist: true });
  // Temp schema wins name lookup, so every bare `tasks` reference (incl. run_sql) hides soft-deleted rows.
  db.exec("CREATE TEMP VIEW tasks AS SELECT * FROM main.tasks WHERE deleted_at IS NULL");
  return db;
}

// A task's moment: when it finished, else started, else was created.
const WHEN = "COALESCE(finished_at, started_at, created_at)";
// The original plan; rows from before planned_minutes existed fall back to the timebox.
const PLANNED = "COALESCE(planned_minutes, estimated_minutes)";

/** Local-time day range [from, to] (YYYY-MM-DD, inclusive) -> UTC ISO bounds [start, end). */
function bounds(from?: string, to?: string): [string | null, string | null] {
  const edge = (d: string | undefined, plus: number) => {
    if (!d) return null;
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(d);
    if (!m) throw new Error(`bad date "${d}", expected YYYY-MM-DD`);
    return new Date(+m[1], +m[2] - 1, +m[3] + plus).toISOString();
  };
  return [edge(from, 0), edge(to, 1)];
}

const today = () => {
  const n = new Date();
  return `${n.getFullYear()}-${String(n.getMonth() + 1).padStart(2, "0")}-${String(n.getDate()).padStart(2, "0")}`;
};
const addDays = (d: string, n: number) => {
  const [y, m, day] = d.split("-").map(Number);
  const t = new Date(y, m - 1, day + n);
  return `${t.getFullYear()}-${String(t.getMonth() + 1).padStart(2, "0")}-${String(t.getDate()).padStart(2, "0")}`;
};

const COLS = "id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at";

export function listTasks(db: Database.Database, a: { from?: string; to?: string; status?: string; search?: string; limit?: number }) {
  const [start, end] = bounds(a.from, a.to);
  const where = ["1=1"];
  const args: unknown[] = [];
  if (start) { where.push(`julianday(${WHEN}) >= julianday(?)`); args.push(start); }
  if (end) { where.push(`julianday(${WHEN}) < julianday(?)`); args.push(end); }
  if (a.status) { where.push("status = ?"); args.push(a.status); }
  if (a.search) { where.push("(title LIKE ? ESCAPE '\\' OR comments LIKE ? ESCAPE '\\')"); const p = `%${a.search.replace(/[\\%_]/g, "\\$&")}%`; args.push(p, p); }
  args.push(Math.min(a.limit ?? 50, ROW_CAP));
  return db.prepare(`SELECT ${COLS} FROM tasks WHERE ${where.join(" AND ")} ORDER BY ${WHEN} DESC LIMIT ?`).all(...args);
}

export function daySummary(db: Database.Database, date: string) {
  const tasks = listTasks(db, { from: date, to: date, limit: ROW_CAP }) as { status: string; actual_seconds: number | null }[];
  const secs = tasks.reduce((s, t) => s + (t.actual_seconds ?? 0), 0);
  return {
    date,
    total_focus_minutes: Math.round(secs / 6) / 10,
    done: tasks.filter((t) => t.status === "done").length,
    not_done: tasks.filter((t) => t.status === "not_done").length,
    tasks,
  };
}

export function estimateAccuracy(db: Database.Database, from?: string, to?: string) {
  const end = to ?? today();
  const start = from ?? addDays(end, -6);
  const [s, e] = bounds(start, end);
  const rows = db.prepare(
    `SELECT id, title, ${PLANNED} AS planned_minutes, estimated_minutes, actual_seconds FROM tasks
     WHERE status = 'done' AND ${PLANNED} > 0 AND actual_seconds IS NOT NULL
       AND julianday(${WHEN}) >= julianday(?) AND julianday(${WHEN}) < julianday(?) ORDER BY ${WHEN}`,
  ).all(s, e) as { id: string; title: string; planned_minutes: number; estimated_minutes: number; actual_seconds: number }[];
  const tasks = rows.map((r) => {
    const actual_minutes = Math.round(r.actual_seconds / 6) / 10;
    return { ...r, extended_minutes: r.estimated_minutes - r.planned_minutes, actual_minutes, ratio: Math.round((r.actual_seconds / 60 / r.planned_minutes) * 100) / 100 };
  });
  const mean = tasks.length ? tasks.reduce((s, t) => s + t.ratio, 0) / tasks.length : null;
  return { from: start, to: end, count: tasks.length, mean_ratio: mean === null ? null : Math.round(mean * 100) / 100, note: "ratio = actual / planned (the original plan, before any +30); above 1 means it took longer than planned", tasks };
}

export function getQueue(db: Database.Database) {
  return db.prepare(
    `SELECT ${COLS} FROM tasks WHERE status IN ('running','paused','queued')
     ORDER BY CASE status WHEN 'running' THEN 0 WHEN 'paused' THEN 1 ELSE 2 END, created_at`,
  ).all();
}

export function runSql(db: Database.Database, sql: string) {
  if (!/^\s*(select|with)\b/i.test(sql)) throw new Error("only SELECT statements are allowed");
  if (/\bmain\s*\./i.test(sql)) throw new Error("query the `tasks` view, not main.*");
  const stmt = db.prepare(sql); // better-sqlite3 throws on multiple statements
  if (!stmt.reader) throw new Error("only SELECT statements are allowed");
  const rows: unknown[] = [];
  for (const r of stmt.iterate()) {
    if (rows.length === ROW_CAP) return { rows, truncated: true };
    rows.push(r);
  }
  return { rows, truncated: false };
}

const out = (v: unknown) => ({ content: [{ type: "text" as const, text: JSON.stringify(v, null, 2) }] });
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).describe("YYYY-MM-DD, local time");

export function createServer(db: Database.Database) {
  const s = new McpServer({ name: "interval-mcp", version: "0.1.0" });
  const ro = { readOnlyHint: true };
  s.registerTool("list_tasks", {
    description: "List timeboxed tasks, newest first. A task's date is its finish time, else start time, else creation time (local days).",
    inputSchema: { from: date.optional(), to: date.optional(), status: z.enum(STATUSES).optional(), search: z.string().optional().describe("matches title or comments"), limit: z.number().int().min(1).max(ROW_CAP).optional() },
    annotations: ro,
  }, async (a) => out(listTasks(db, a)));
  s.registerTool("day_summary", {
    description: "Summary of one local day: total focus minutes, done/not_done counts, and the tasks.",
    inputSchema: { date }, annotations: ro,
  }, async (a) => out(daySummary(db, a.date)));
  s.registerTool("estimate_accuracy", {
    description: "Planned vs actual for finished tasks in a range (default last 7 days) with mean actual/planned ratio. extended_minutes is how much the timebox grew past the plan.",
    inputSchema: { from: date.optional(), to: date.optional() }, annotations: ro,
  }, async (a) => out(estimateAccuracy(db, a.from, a.to)));
  s.registerTool("get_queue", {
    description: "Running, paused and queued tasks, in that order, oldest first.",
    inputSchema: {}, annotations: ro,
  }, async () => out(getQueue(db)));
  s.registerTool("run_sql", {
    description: `Read-only SELECT against table tasks(id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at). Single statement, max ${ROW_CAP} rows. Timestamps are ISO8601 UTC. planned_minutes is the original plan (null on old rows); estimated_minutes is the final timebox incl. extensions.`,
    inputSchema: { sql: z.string() }, annotations: ro,
  }, async (a) => {
    try { return out(runSql(db, a.sql)); }
    catch (e) { return { ...out({ error: (e as Error).message }), isError: true }; }
  });
  return s;
}
