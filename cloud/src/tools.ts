import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";

const ROW_CAP = 500;
export const STATUSES = ["queued", "running", "paused", "done", "not_done"] as const;
const DEFAULT_TZ = "Europe/Madrid";
const WHEN = "COALESCE(finished_at, started_at, created_at)";
const PLANNED = "COALESCE(planned_minutes, estimated_minutes)";
const COLS = "id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at, planned_start, backlog, extensions";
const LIVE = "tasks AS (SELECT * FROM main.tasks WHERE deleted_at IS NULL)";

function tzOffset(ms: number, tz: string) {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" })
      .formatToParts(new Date(ms)).map((x) => [x.type, +x.value]),
  );
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(ms / 1000) * 1000;
}

function wall(guess: number, tz: string) {
  const t = guess - tzOffset(guess, tz);
  return guess - tzOffset(t, tz);
}

export function dayEdge(date: string, tz: string, plus = 0) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date);
  if (!m) throw new Error(`bad date "${date}", expected YYYY-MM-DD`);
  return new Date(wall(Date.UTC(+m[1], +m[2] - 1, +m[3] + plus), tz)).toISOString();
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
  const tasks = ((await listTasks(db, { from: date, to: date, limit: ROW_CAP, tz })) as { status: string; actual_seconds: number; backlog: number }[]).filter((t) => !t.backlog);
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
    `SELECT id, title, ${PLANNED} AS planned_minutes, estimated_minutes, actual_seconds, extensions FROM tasks
     WHERE status = 'done' AND ${PLANNED} > 0
       AND julianday(${WHEN}) >= julianday(?) AND julianday(${WHEN}) < julianday(?) ORDER BY ${WHEN}`,
    dayEdge(start, tz), dayEdge(end, tz, 1))) as { id: string; title: string; planned_minutes: number; estimated_minutes: number; actual_seconds: number; extensions: number }[];
  const tasks = rows.map((r) => ({
    ...r,
    extended_minutes: r.estimated_minutes - r.planned_minutes,
    actual_minutes: Math.round(r.actual_seconds / 6) / 10,
    ratio: Math.round((r.actual_seconds / 60 / r.planned_minutes) * 100) / 100,
  }));
  const mean = tasks.length ? tasks.reduce((s, t) => s + t.ratio, 0) / tasks.length : null;
  const extended = tasks.filter((t) => t.extensions > 0);
  const extra = extended.reduce((s, t) => s + t.actual_seconds / 60 - t.planned_minutes, 0);
  return {
    from: start, to: end, count: tasks.length, mean_ratio: mean === null ? null : Math.round(mean * 100) / 100,
    extended_count: extended.length,
    extended_share: tasks.length ? Math.round((extended.length / tasks.length) * 100) / 100 : null,
    extended_avg_extra_minutes: extended.length ? Math.round((extra / extended.length) * 10) / 10 : null,
    note: "ratio = actual / planned (the original plan, before any extension); above 1 means it took longer than planned. actual includes overtime worked after time's up. extensions = times the timebox was extended; extended_avg_extra_minutes = mean (actual - planned) minutes over extended tasks",
    tasks,
  };
}

export const getQueue = (db: D1Database) =>
  all(db, `SELECT ${COLS} FROM tasks WHERE status IN ('running','paused','queued') AND backlog = 0
    ORDER BY CASE status WHEN 'running' THEN 0 WHEN 'paused' THEN 1 ELSE 2 END, created_at`);

const FORBIDDEN = /\b(attach|detach|pragma|insert|update|delete|drop|alter|create|replace|vacuum|reindex)\b|load_extension|\bmain\s*\.|\btemp\s*\.|sqlite_|d1_|pragma_/i;

export async function runSql(db: D1Database, sql: string) {
  const q = sql.trim().replace(/;\s*$/, "");
  const m = /^(select|with)\b(\s+recursive\b)?/i.exec(q);
  if (!m) throw new Error("only SELECT statements are allowed");
  if (q.includes(";")) throw new Error("single statement only");
  if (FORBIDDEN.test(q)) throw new Error("query uses a forbidden keyword or table; query only the `tasks` table with SELECT");
  const full = m[1].toLowerCase() === "with"
    ? `WITH${m[2] ?? ""} ${LIVE}, ${q.slice(m[0].length).trimStart()}`
    : `WITH ${LIVE} ${q}`;
  const rows = (await db.prepare(full).all<Row>()).results;
  return { rows: rows.slice(0, ROW_CAP), truncated: rows.length > ROW_CAP };
}


const SYNCED = "strftime('%Y-%m-%dT%H:%M:%fZ','now')";
const FIVE_MIN = 300_000;
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,3})?)?(Z|[+-]\d{2}:\d{2})$/;
const BLOCK_END = "julianday(started_at) + (CASE status WHEN 'running' THEN estimated_minutes * 60 ELSE actual_seconds END) / 86400.0";

export function parseStart(s: string, tz: string) {
  const t = ISO.test(s) ? Date.parse(s) : NaN;
  if (Number.isFinite(t)) return t;
  const m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(s);
  if (!m) throw new Error(`bad planned_start "${s}", expected ISO8601 with offset (2026-12-13T15:30:00Z) or HH:mm`);
  const [y, mo, d] = today(tz).split("-").map(Number);
  return wall(Date.UTC(y, mo - 1, d, +m[1], +m[2]), tz);
}

async function place(db: D1Database, at: number, tz: string) {
  if (at < Date.now() - 60_000) throw new Error("can't place in the past");
  const blocks = (await all(db,
    `SELECT title, status, started_at, estimated_minutes, actual_seconds FROM tasks
     WHERE status != 'queued' AND started_at IS NOT NULL AND ${BLOCK_END} > julianday(?) ORDER BY started_at`,
    new Date(at).toISOString())) as { title: string; status: string; started_at: string; estimated_minutes: number; actual_seconds: number }[];
  let note: string | undefined;
  for (const b of blocks) {
    const s = Date.parse(b.started_at);
    const e = s + (b.status === "running" ? b.estimated_minutes * 60 : b.actual_seconds) * 1000;
    if (at < s || at >= e) continue;
    at = Math.ceil(e / FIVE_MIN) * FIVE_MIN;
    const local = new Intl.DateTimeFormat("en-GB", { timeZone: tz, hour: "2-digit", minute: "2-digit" }).format(at);
    note = `moved to ${local} (${tz}) to start after ${b.status === "running" ? "the running" : "finished"} task "${b.title}"`;
  }
  return { planned_start: new Date(at).toISOString(), note };
}

const getTask = async (db: D1Database, id: string) => (await all(db, `SELECT ${COLS} FROM tasks WHERE id = ?`, id))[0];

const queuedInsert = (db: D1Database, title: string, minutes: number, plannedStart: string | null, backlog: boolean, only = "1", ...onlyArgs: unknown[]) => {
  const id = crypto.randomUUID().toUpperCase();
  const now = new Date().toISOString();
  const stmt = db.prepare(`INSERT INTO tasks (id, title, estimated_minutes, planned_minutes, actual_seconds, status, comments, created_at, updated_at, planned_start, check_in_minutes, backlog, synced_at)
    SELECT ?, ?, ?, ?, 0, 'queued', '', ?, ?, ?, NULL, ?, ${SYNCED} WHERE ${only}`).bind(id, title, minutes, minutes, now, now, plannedStart, backlog ? 1 : 0, ...onlyArgs);
  return { id, stmt };
};

const insertQueued = async (db: D1Database, title: string, minutes: number, plannedStart: string | null, backlog: boolean) => {
  const { id, stmt } = queuedInsert(db, title, minutes, plannedStart, backlog);
  await stmt.run();
  return id;
};

export async function addTask(db: D1Database, a: { title: string; minutes: number; planned_start?: string; backlog?: boolean; tz?: string }) {
  const tz = a.tz ?? DEFAULT_TZ;
  if (a.backlog && a.planned_start) throw new Error("a backlog task has no planned_start; add it to the backlog, then plan_task it");
  const p = a.planned_start ? await place(db, parseStart(a.planned_start, tz), tz) : { planned_start: null, note: undefined };
  const id = await insertQueued(db, a.title, a.minutes, p.planned_start, !!a.backlog);
  return { ...(await getTask(db, id)), ...(p.note && { note: p.note }) };
}

export async function requeueTask(db: D1Database, a: { id: string; minutes?: number }) {
  const row = (await all(db, `SELECT title, status, updated_at, ${PLANNED} AS planned FROM tasks WHERE id = ?`, a.id))[0] as { title: string; status: string; updated_at: string; planned: number } | undefined;
  if (!row) throw new Error(`no task with id ${a.id}`);
  if (row.status === "queued") throw new Error("task is already queued");
  if (row.status === "running") throw new Error("a running task can't be requeued, stop it first");
  if (row.status === "done") throw new Error("a done task can't be requeued");
  const updated = new Date(Math.max(Date.now(), (Date.parse(row.updated_at) || 0) + 1)).toISOString();
  const still = "EXISTS (SELECT 1 FROM tasks WHERE id = ? AND status IN ('paused', 'not_done') AND deleted_at IS NULL AND updated_at = ?)";
  const { id, stmt } = queuedInsert(db, row.title, a.minutes ?? Math.min(Math.max(row.planned, 5), 480), null, false, still, a.id, row.updated_at);
  const [, removed] = await db.batch([stmt, db.prepare(`UPDATE tasks SET deleted_at = ?, updated_at = ?, synced_at = ${SYNCED}
    WHERE id = ? AND status IN ('paused', 'not_done') AND deleted_at IS NULL AND updated_at = ?`).bind(updated, updated, a.id, row.updated_at)]);
  if (!removed.meta.changes) throw new Error("task changed meanwhile, read it again and retry");
  return getTask(db, id);
}

async function changeQueued(db: D1Database, id: string, set: Record<string, unknown>) {
  const row = (await all(db, "SELECT status, updated_at FROM tasks WHERE id = ?", id))[0] as { status: string; updated_at: string } | undefined;
  if (!row) throw new Error(`no task with id ${id}`);
  if (row.status !== "queued") throw new Error("finished or running tasks can't be changed");
  const updated = new Date(Math.max(Date.now(), (Date.parse(row.updated_at) || 0) + 1)).toISOString();
  const cols = Object.keys(set);
  const r = await db.prepare(`UPDATE tasks SET ${cols.map((c) => `${c} = ?`).join(", ")}, updated_at = ?, synced_at = ${SYNCED}
    WHERE id = ? AND status = 'queued' AND deleted_at IS NULL AND updated_at = ?`).bind(...Object.values(set), updated, id, row.updated_at).run();
  if (!r.meta.changes) throw new Error("task changed meanwhile, read it again and retry");
  return getTask(db, id);
}

export async function moveTask(db: D1Database, a: { id: string; planned_start: string; tz?: string }) {
  const tz = a.tz ?? DEFAULT_TZ;
  const p = await place(db, parseStart(a.planned_start, tz), tz);
  return { ...(await changeQueued(db, a.id, { planned_start: p.planned_start, backlog: 0 })), ...(p.note && { note: p.note }) };
}

export const planTask = (db: D1Database, id: string) => changeQueued(db, id, { planned_start: null, backlog: 0 });

export function updateTask(db: D1Database, a: { id: string; title?: string; minutes?: number }) {
  if (a.title === undefined && a.minutes === undefined) throw new Error("nothing to update: pass title and/or minutes");
  return changeQueued(db, a.id, {
    ...(a.title !== undefined && { title: a.title }),
    ...(a.minutes !== undefined && { estimated_minutes: a.minutes, planned_minutes: a.minutes }),
  });
}

export async function deleteTask(db: D1Database, id: string) {
  await changeQueued(db, id, { deleted_at: new Date().toISOString() });
  return { deleted: id };
}

const out = (v: unknown) => ({ content: [{ type: "text" as const, text: JSON.stringify(v, null, 2) }] });
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).describe("YYYY-MM-DD, local time in tz");
const tz = z.string().optional().describe(`IANA time zone for local days, default ${DEFAULT_TZ}`);
const safe = (f: () => Promise<unknown>) => f().then(out, (e) => ({ ...out({ error: (e as Error).message }), isError: true }));

export function createServer(db: D1Database, onWrite: () => Promise<void> = async () => {}) {
  const wrote = async <T>(f: () => Promise<T>) => { const r = await f(); await onWrite(); return r; };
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
    description: "Planned vs actual for finished tasks in a range (default last 7 days) with mean actual/planned ratio. extended_minutes is how much the timebox grew past the plan; extensions is how many times it was extended. extended_count, extended_share and extended_avg_extra_minutes summarize extended tasks.",
    inputSchema: { from: date.optional(), to: date.optional(), tz }, annotations: ro,
  }, (a) => safe(() => estimateAccuracy(db, a.from, a.to, a.tz)));
  s.registerTool("get_queue", {
    description: "Running, paused and queued tasks, in that order, oldest first. Backlog tasks are not on the plan and are left out (list_tasks shows them with backlog = 1).",
    inputSchema: {}, annotations: ro,
  }, () => safe(() => getQueue(db)));
  s.registerTool("run_sql", {
    description: `Read-only SELECT against table tasks(id, title, planned_minutes, estimated_minutes, actual_seconds, status, comments, created_at, started_at, finished_at, planned_start, backlog, extensions). Single statement, max ${ROW_CAP} rows. Timestamps are ISO8601 UTC. planned_minutes is the original plan (null on old rows); estimated_minutes is the final timebox incl. extensions. backlog = 1 marks an unscheduled queued task that is not on the plan. extensions counts how often the timebox was extended. actual_seconds includes overtime worked after time's up.`,
    inputSchema: { sql: z.string() }, annotations: ro,
  }, (a) => safe(() => runSql(db, a.sql)));
  const rules = "Only queued (unstarted) tasks can be changed; done, not done, stopped and running tasks never move.";
  const placing = "Placement rules: planned_start may not be in the past (error \"can't place in the past\"); a start inside a finished or running task's time span moves to that task's end, rounded up to 5 min, and the result's `note` says so. The notch app then pushes later unstarted tasks along so nothing overlaps.";
  const id = z.string().min(1).max(100).describe("task id (from get_queue or list_tasks)");
  const title = z.string().trim().min(1).max(200);
  const minutes = z.number().int().min(5).max(480);
  const start = z.string().describe('ISO8601 with offset (e.g. "2026-12-13T15:30:00+01:00") or "HH:mm" for today in tz');
  s.registerTool("add_task", {
    description: `Add an unstarted task to the plan. Without planned_start it flows into the first free gap of the queue; with it, it is pinned to that time. With backlog: true it goes to the backlog instead (not on the plan, no planned_start) until plan_task or move_task. ${placing} Returns the new row.`,
    inputSchema: { title: title.describe("1-200 chars, trimmed"), minutes: minutes.default(20).describe("planned length, 5-480, default 20"), planned_start: start.optional(), backlog: z.boolean().default(false).describe("park it in the backlog, default false"), tz },
  }, (a) => safe(() => wrote(() => addTask(db, a))));
  s.registerTool("requeue_task", {
    description: "Put a paused or not_done task back on the plan as a new unstarted task with the same title. minutes defaults to the original's planned length (5-480). It flows into the first free gap like add_task. The original is deleted and its worked time is dropped. Done, running, queued and deleted tasks can't be requeued. Returns the new row.",
    inputSchema: { id, minutes: minutes.optional() },
  }, (a) => safe(() => wrote(() => requeueTask(db, a))));
  s.registerTool("move_task", {
    description: `Pin a queued task to a new start time; a backlog task moves onto the plan. ${rules} ${placing}`,
    inputSchema: { id, planned_start: start, tz },
  }, (a) => safe(() => wrote(() => moveTask(db, a))));
  s.registerTool("plan_task", {
    description: `Move a backlog task onto the plan, unpinned: it flows into the first free gap of the queue. Use move_task to pin it to a time instead. ${rules}`,
    inputSchema: { id },
  }, (a) => safe(() => wrote(() => planTask(db, a.id))));
  s.registerTool("update_task", {
    description: `Rename a queued task and/or change its planned length (minutes 5-480). ${rules}`,
    inputSchema: { id, title: title.optional(), minutes: minutes.optional() },
  }, (a) => safe(() => wrote(() => updateTask(db, a))));
  s.registerTool("delete_task", {
    description: `Remove a queued task from the plan (soft delete, syncs to every laptop). ${rules}`,
    inputSchema: { id }, annotations: { destructiveHint: true },
  }, (a) => safe(() => wrote(() => deleteTask(db, a.id))));
  return s;
}
