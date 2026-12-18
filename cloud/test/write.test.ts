import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { dayEdge, parseStart, requeueTask } from "../src/tools";

const bearer = { Authorization: "Bearer test-token" };
const rpc = (method: string, params: unknown, headers: Record<string, string> = bearer) =>
  SELF.fetch("https://x/mcp", { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
const call = async (name: string, args: unknown) => {
  const j: any = await (await rpc("tools/call", { name, arguments: args })).json();
  if (j.error) return { isError: true, data: { error: j.error.message } };
  const text = j.result.content[0].text;
  let data: any;
  try { data = JSON.parse(text); } catch { data = { error: text }; }
  return { isError: !!j.result.isError, data };
};
const put = (tasks: unknown[]) => SELF.fetch("https://x/api/tasks", { method: "PUT", headers: { ...bearer, "Content-Type": "application/json" }, body: JSON.stringify({ tasks }) });
const pull = (since = "") => SELF.fetch(`https://x/api/tasks?since=${since}`, { headers: bearer }).then((r) => r.json() as Promise<any>);
const byId = async (id: string) => (await pull()).tasks.find((t: any) => t.id === id);
const iso = (ms: number) => new Date(ms).toISOString();
const MIN = 60_000;
const up5 = (ms: number) => Math.ceil(ms / (5 * MIN)) * 5 * MIN;
const row = (o: Record<string, unknown>) => ({
  title: "t", estimated_minutes: 30, actual_seconds: 0, status: "queued", comments: "", created_at: iso(Date.now() - 3600_000),
  started_at: null, finished_at: null, deleted_at: null, updated_at: iso(Date.now() - 3600_000), ...o,
});

describe("write tools", () => {
  it("are listed with their rules", async () => {
    const j: any = await (await rpc("tools/list", {})).json();
    const tools = Object.fromEntries(j.result.tools.map((t: any) => [t.name, t.description]));
    for (const name of ["add_task", "move_task", "plan_task", "update_task", "delete_task"]) expect(tools[name]).toMatch(/queued|unstarted/);
    expect(tools.add_task).toMatch(/past/);
    expect(tools.move_task).toMatch(/finished or running/);
  });

  it("need auth", async () => {
    for (const h of [{}, { Authorization: "Bearer nope" }]) expect((await rpc("tools/call", { name: "add_task", arguments: { title: "x" } }, h)).status).toBe(401);
    expect((await pull()).tasks).toEqual([]);
  });

  it("add_task inserts a queued row that syncs down", async () => {
    const { now } = await pull();
    const { isError, data } = await call("add_task", { title: "  write intro  " });
    expect(isError).toBe(false);
    expect(data).toMatchObject({ title: "write intro", status: "queued", planned_minutes: 20, estimated_minutes: 20, actual_seconds: 0, planned_start: null });
    const synced = (await pull(now)).tasks;
    expect(synced.map((t: any) => t.id)).toEqual([data.id]);
    expect(synced[0]).toMatchObject({ check_in_minutes: null, deleted_at: null });
    expect(synced[0].updated_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/);
    expect(synced[0].created_at).toBe(synced[0].updated_at);
  });

  it("add_task validates title and minutes", async () => {
    for (const a of [{ title: "   " }, { title: "x".repeat(201) }, { title: "x", minutes: 4 }, { title: "x", minutes: 481 }, { title: "x", minutes: 2.5 }]) {
      expect((await call("add_task", a)).isError, JSON.stringify(a)).toBe(true);
    }
    expect((await call("add_task", { title: "x".repeat(200), minutes: 480 })).isError).toBe(false);
    expect((await call("add_task", { title: "x", planned_start: "tomorrow" })).isError).toBe(true);
    expect((await pull()).tasks).toHaveLength(1);
  });

  it("parses HH:mm as today in tz and ISO with an offset", () => {
    const madrid = new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Madrid" }).format(new Date());
    expect(parseStart("00:00", "Europe/Madrid")).toBe(Date.parse(dayEdge(madrid, "Europe/Madrid")));
    expect(parseStart("15:30", "UTC") - Date.parse(dayEdge(new Date().toISOString().slice(0, 10), "UTC"))).toBe(15.5 * 3600_000);
    expect(parseStart("2026-12-13T15:30:00+01:00", "UTC")).toBe(Date.parse("2026-12-13T14:30:00Z"));
    for (const bad of ["24:00", "9:30", "2026-12-13T15:30:00", "2026-12-13"]) expect(() => parseStart(bad, "UTC")).toThrow();
  });

  it("can't place in the past", async () => {
    const r = await call("add_task", { title: "late", planned_start: iso(Date.now() - 10 * MIN) });
    expect(r).toEqual({ isError: true, data: { error: "can't place in the past" } });
    expect((await pull()).tasks).toEqual([]);
    const { data } = await call("add_task", { title: "x", planned_start: iso(Date.now() + 30 * MIN) });
    expect((await call("move_task", { id: data.id, planned_start: iso(Date.now() - 2 * MIN) })).data.error).toBe("can't place in the past");
    expect((await byId(data.id)).planned_start).toBe(data.planned_start);
  });

  it("a start inside a finished or running block snaps to its end, cascading, and says so", async () => {
    const now = Date.now();
    const doneEnd = now + 2 * MIN;
    const runStart = up5(doneEnd);
    await put([
      row({ id: "done", title: "spec", status: "done", started_at: iso(now - 5 * MIN), actual_seconds: 7 * 60, finished_at: iso(doneEnd) }),
      row({ id: "run", title: "build", status: "running", started_at: iso(runStart), estimated_minutes: 33 }),
    ]);
    const { data } = await call("add_task", { title: "after", minutes: 30, planned_start: iso(now) });
    expect(data.planned_start).toBe(iso(up5(runStart + 33 * MIN)));
    expect(data.note).toMatch(/after the running task "build"/);
    const free = await call("add_task", { title: "free", planned_start: iso(runStart + 3 * 3600_000) });
    expect(free.data.planned_start).toBe(iso(runStart + 3 * 3600_000));
    expect(free.data.note).toBeUndefined();
    const moved = await call("move_task", { id: free.data.id, planned_start: iso(now + MIN) });
    expect(moved.data.planned_start).toBe(data.planned_start);
    expect(await byId("done")).toMatchObject({ status: "done", started_at: iso(now - 5 * MIN), actual_seconds: 420, planned_start: null });
  });

  it("finished and running tasks are immutable", async () => {
    const stamp = "2026-12-01T09:00:00.000Z";
    await put(["done", "not_done", "paused", "running"].map((status) =>
      row({ id: status, status, started_at: "2026-12-01T08:00:00Z", actual_seconds: 600, updated_at: stamp })));
    for (const id of ["done", "not_done", "paused", "running"]) {
      for (const [name, args] of [["move_task", { planned_start: iso(Date.now() + 3600_000) }], ["update_task", { title: "hijack" }], ["delete_task", {}]] as const) {
        expect((await call(name, { id, ...args })).data.error, `${name} ${id}`).toBe("finished or running tasks can't be changed");
      }
      expect(await byId(id)).toMatchObject({ status: id, title: "t", updated_at: stamp, deleted_at: null, planned_start: null });
    }
    expect((await call("move_task", { id: "nope", planned_start: iso(Date.now() + 3600_000) })).data.error).toBe("no task with id nope");
  });

  it("update_task changes title and both minute columns, and wins last-write-wins over a future stamp", async () => {
    await put([row({ id: "q", updated_at: "2099-01-01T00:00:00.000Z" })]);
    const { data } = await call("update_task", { id: "q", title: " renamed ", minutes: 45 });
    expect(data).toMatchObject({ title: "renamed", estimated_minutes: 45, planned_minutes: 45, status: "queued" });
    expect((await byId("q")).updated_at).toBe("2099-01-01T00:00:00.001Z");
    expect((await call("update_task", { id: "q" })).isError).toBe(true);
    expect((await call("update_task", { id: "q", minutes: 500 })).isError).toBe(true);
  });

  it("delete_task soft-deletes and the deletion syncs via GET", async () => {
    const { data } = await call("add_task", { title: "gone soon" });
    const { now } = await pull();
    expect((await call("delete_task", { id: data.id })).data).toEqual({ deleted: data.id });
    const synced = (await pull(now)).tasks;
    expect(synced.map((t: any) => t.id)).toEqual([data.id]);
    expect(synced[0].deleted_at).not.toBeNull();
    expect((await call("get_queue", {})).data).toEqual([]);
    expect((await call("delete_task", { id: data.id })).data.error).toBe(`no task with id ${data.id}`);
  });

  it("backlog tasks stay off the queue and day summary until planned", async () => {
    const plain = (await call("add_task", { title: "today" })).data;
    const { isError, data } = await call("add_task", { title: "someday", backlog: true });
    expect(isError).toBe(false);
    expect(data).toMatchObject({ status: "queued", backlog: 1, planned_start: null });
    expect(plain.backlog).toBe(0);
    expect((await byId(data.id)).backlog).toBe(1);
    expect((await call("get_queue", {})).data.map((t: any) => t.id)).toEqual([plain.id]);
    const day = new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Madrid" }).format(new Date());
    expect((await call("day_summary", { date: day })).data.tasks.map((t: any) => t.id)).toEqual([plain.id]);
    expect((await call("list_tasks", { status: "queued" })).data.find((t: any) => t.id === data.id).backlog).toBe(1);
    expect((await call("run_sql", { sql: "SELECT count(*) AS n FROM tasks WHERE backlog = 1" })).data.rows[0].n).toBe(1);
    expect((await call("add_task", { title: "x", backlog: true, planned_start: "23:59" })).isError).toBe(true);

    const { now } = await pull();
    const planned = await call("plan_task", { id: data.id });
    expect(planned.isError).toBe(false);
    expect(planned.data).toMatchObject({ backlog: 0, planned_start: null });
    expect((await pull(now)).tasks.map((t: any) => [t.id, t.backlog])).toEqual([[data.id, 0]]);
    expect((await call("get_queue", {})).data.map((t: any) => t.id)).toEqual([plain.id, data.id]);
  });

  it("move_task pins a backlog task onto the plan", async () => {
    const { data } = await call("add_task", { title: "someday", backlog: true });
    const at = up5(Date.now() + 120 * MIN);
    const moved = await call("move_task", { id: data.id, planned_start: iso(at) });
    expect(moved.isError).toBe(false);
    expect(moved.data).toMatchObject({ backlog: 0, planned_start: iso(at) });
    expect((await call("get_queue", {})).data.map((t: any) => t.id)).toEqual([data.id]);
  });

  it("plan_task follows the write rules", async () => {
    await put([row({ id: "done1", status: "done", backlog: 1, started_at: iso(Date.now() - 3600_000), finished_at: iso(Date.now() - 1800_000), actual_seconds: 1800 })]);
    expect((await call("plan_task", { id: "done1" })).data.error).toBe("finished or running tasks can't be changed");
    expect((await call("plan_task", { id: "nope" })).data.error).toBe("no task with id nope");
  });

  it("requeue_task replaces a not_done or paused task with a new queued row and deletes the original", async () => {
    await put(["not_done", "paused"].map((status) =>
      row({ id: status, title: `was ${status}`, status, planned_minutes: 25, estimated_minutes: 40, started_at: "2026-12-01T08:00:00Z", actual_seconds: 2400, updated_at: iso(Date.now() - 3600_000) })));
    for (const id of ["not_done", "paused"]) {
      const { now } = await pull();
      const { isError, data } = await call("requeue_task", { id });
      expect(isError).toBe(false);
      expect(data).toMatchObject({ title: `was ${id}`, status: "queued", planned_minutes: 25, estimated_minutes: 25, actual_seconds: 0, started_at: null, planned_start: null, backlog: 0 });
      expect(data.id).not.toBe(id);
      const synced = (await pull(now)).tasks;
      expect(synced.map((t: any) => t.id).sort()).toEqual([id, data.id].sort());
      const gone = synced.find((t: any) => t.id === id);
      expect(gone.deleted_at).not.toBeNull();
      expect(Date.parse(gone.updated_at)).toBeGreaterThan(Date.now() - 60_000);
      expect((await call("get_queue", {})).data.map((t: any) => t.id)).toContain(data.id);
      expect((await call("list_tasks", {})).data.map((t: any) => t.id)).not.toContain(id);
    }
  });

  it("requeue_task uses the override minutes and falls back to estimated_minutes on old rows", async () => {
    await put([row({ id: "a", status: "not_done", estimated_minutes: 50, actual_seconds: 60 }), row({ id: "b", status: "not_done", estimated_minutes: 50 })]);
    expect((await call("requeue_task", { id: "a" })).data).toMatchObject({ planned_minutes: 50, estimated_minutes: 50 });
    expect((await call("requeue_task", { id: "b", minutes: 15 })).data).toMatchObject({ planned_minutes: 15, estimated_minutes: 15 });
    expect((await call("requeue_task", { id: "b", minutes: 4 })).isError).toBe(true);
  });

  it("requeue_task refuses done, running and queued tasks, unknown ids and deleted rows and changes nothing", async () => {
    await put([
      row({ id: "run", status: "running", started_at: iso(Date.now() - MIN) }),
      row({ id: "q" }),
      row({ id: "fin", status: "done", actual_seconds: 60 }),
      row({ id: "gone", status: "paused", deleted_at: iso(Date.now() - MIN) }),
      row({ id: "gone2", status: "not_done", deleted_at: iso(Date.now() - MIN) }),
    ]);
    expect((await call("requeue_task", { id: "run" })).data.error).toMatch(/running task can't be requeued/);
    expect((await call("requeue_task", { id: "q" })).data.error).toBe("task is already queued");
    expect((await call("requeue_task", { id: "fin" })).data.error).toBe("a done task can't be requeued");
    expect((await call("requeue_task", { id: "nope" })).data.error).toBe("no task with id nope");
    expect((await call("requeue_task", { id: "gone" })).data.error).toBe("no task with id gone");
    expect((await call("requeue_task", { id: "gone2" })).data.error).toBe("no task with id gone2");
    expect((await pull()).tasks).toHaveLength(5);
    expect(await byId("fin")).toMatchObject({ status: "done", deleted_at: null });
  });

  it("requeue_task adds nothing and deletes nothing when the original changed since it was read", async () => {
    await put([row({ id: "p", status: "paused", updated_at: iso(Date.now() - 3600_000) })]);
    const racing = { prepare: (q: string) => env.DB.prepare(q), batch: async (s: any[]) => { await put([row({ id: "p", status: "paused", updated_at: iso(Date.now() - 1000) })]); return env.DB.batch(s); } } as unknown as D1Database;
    await expect(requeueTask(racing, { id: "p" })).rejects.toThrow(/changed meanwhile/);
    expect((await pull()).tasks.map((t: any) => t.id)).toEqual(["p"]);
    expect(await byId("p")).toMatchObject({ status: "paused", deleted_at: null });
  });

  it("requeue_task needs auth and is listed", async () => {
    expect((await rpc("tools/call", { name: "requeue_task", arguments: { id: "x" } }, {})).status).toBe(401);
    const j: any = await (await rpc("tools/list", {})).json();
    expect(j.result.tools.map((t: any) => t.name)).toContain("requeue_task");
  });
});
