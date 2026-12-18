import { SELF } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";

const H = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
const rpc = (url: string, method: string, params: unknown, headers: Record<string, string> = {}) =>
  SELF.fetch(url, { method: "POST", headers: { ...H, ...headers }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
const bearer = { Authorization: "Bearer test-token" };
const call = async (name: string, args: unknown) => {
  const j: any = await (await rpc("https://x/mcp", "tools/call", { name, arguments: args }, bearer)).json();
  return { isError: !!j.result.isError, data: JSON.parse(j.result.content[0].text) };
};
const row = (o: Record<string, unknown>) => ({
  title: "t", estimated_minutes: 10, actual_seconds: 600, status: "done", comments: "", started_at: null, finished_at: null, deleted_at: null, ...o,
});

beforeEach(async () => {
  const tasks = [
    row({ id: "live", title: "live one", created_at: "2026-12-01T09:00:00.000Z", finished_at: "2026-12-01T09:30:00.000Z", updated_at: "2026-12-01T09:30:00.000Z" }),
    row({ id: "gone", title: "deleted one", created_at: "2026-12-01T09:00:00.000Z", finished_at: "2026-12-01T09:30:00.000Z", deleted_at: "2026-12-01T10:00:00.000Z", updated_at: "2026-12-01T10:00:00.000Z" }),
    row({ id: "late", title: "late", status: "queued", created_at: "2026-12-01T23:30:00.000Z", updated_at: "2026-12-01T23:30:00.000Z" }),
  ];
  await SELF.fetch("https://x/api/tasks", { method: "PUT", headers: { ...bearer, "Content-Type": "application/json" }, body: JSON.stringify({ tasks }) });
});

describe("mcp", () => {
  it("tools/list works with bearer and with path token", async () => {
    for (const [url, h] of [["https://x/mcp", bearer], ["https://x/test-token/mcp", {}]] as const) {
      const j: any = await (await rpc(url, "tools/list", {}, h)).json();
      expect(j.result.tools.map((t: any) => t.name).sort()).toEqual(["add_task", "day_summary", "delete_task", "estimate_accuracy", "get_queue", "list_tasks", "move_task", "plan_task", "requeue_task", "run_sql", "update_task"]);
    }
  });
  it("hides soft-deleted rows everywhere", async () => {
    expect((await call("list_tasks", { limit: 50 })).data.map((t: any) => t.id).sort()).toEqual(["late", "live"]);
    expect((await call("day_summary", { date: "2026-12-01" })).data.tasks.map((t: any) => t.id)).toEqual(["live"]);
    expect((await call("get_queue", {})).data.map((t: any) => t.id)).toEqual(["late"]);
    expect((await call("estimate_accuracy", { from: "2026-12-01", to: "2026-12-01" })).data.count).toBe(1);
    expect((await call("run_sql", { sql: "SELECT id FROM tasks ORDER BY id" })).data.rows).toEqual([{ id: "late" }, { id: "live" }]);
    expect((await call("run_sql", { sql: "WITH x AS (SELECT 1) SELECT count(*) AS n FROM tasks" })).data.rows).toEqual([{ n: 2 }]);
  });
  it("estimate_accuracy measures against the original plan, not the extended timebox", async () => {
    await SELF.fetch("https://x/api/tasks", { method: "PUT", headers: { ...bearer, "Content-Type": "application/json" }, body: JSON.stringify({ tasks: [
      row({ id: "ext", estimated_minutes: 83, planned_minutes: 30, actual_seconds: 83 * 60, created_at: "2026-12-05T09:00:00.000Z", finished_at: "2026-12-05T10:23:00.000Z", updated_at: "2026-12-05T10:23:00.000Z" }),
    ] }) });
    const { data } = await call("estimate_accuracy", { from: "2026-12-05", to: "2026-12-05" });
    expect(data.tasks.map((t: any) => [t.planned_minutes, t.estimated_minutes, t.extended_minutes, t.ratio])).toEqual([[30, 83, 53, 2.77]]);
    const old = await call("estimate_accuracy", { from: "2026-12-01", to: "2026-12-01" });
    expect(old.data.tasks.map((t: any) => [t.planned_minutes, t.extended_minutes, t.ratio])).toEqual([[10, 0, 1]]);
    expect((await call("list_tasks", { from: "2026-12-05", to: "2026-12-05" })).data[0].planned_minutes).toBe(30);
  });
  it("estimate_accuracy reports extended tasks and list_tasks shows extensions", async () => {
    await SELF.fetch("https://x/api/tasks", { method: "PUT", headers: { ...bearer, "Content-Type": "application/json" }, body: JSON.stringify({ tasks: [
      row({ id: "x1", estimated_minutes: 25, planned_minutes: 15, actual_seconds: 24 * 60, extensions: 2, created_at: "2026-12-06T09:00:00.000Z", finished_at: "2026-12-06T09:30:00.000Z", updated_at: "2026-12-06T09:30:00.000Z" }),
      row({ id: "x2", estimated_minutes: 35, planned_minutes: 30, actual_seconds: 36 * 60, extensions: 1, created_at: "2026-12-06T10:00:00.000Z", finished_at: "2026-12-06T10:40:00.000Z", updated_at: "2026-12-06T10:40:00.000Z" }),
      row({ id: "x3", estimated_minutes: 20, planned_minutes: 20, actual_seconds: 19 * 60, created_at: "2026-12-06T11:00:00.000Z", finished_at: "2026-12-06T11:20:00.000Z", updated_at: "2026-12-06T11:20:00.000Z" }),
    ] }) });
    const { data } = await call("estimate_accuracy", { from: "2026-12-06", to: "2026-12-06" });
    expect([data.count, data.extended_count, data.extended_share, data.extended_avg_extra_minutes]).toEqual([3, 2, 0.67, 7.5]);
    expect(data.tasks.map((t: any) => t.extensions)).toEqual([2, 1, 0]);
    const none = await call("estimate_accuracy", { from: "2026-11-01", to: "2026-11-01" });
    expect([none.data.extended_count, none.data.extended_share, none.data.extended_avg_extra_minutes]).toEqual([0, null, null]);
    const listed = (await call("list_tasks", { from: "2026-12-06", to: "2026-12-06" })).data;
    expect(Object.fromEntries(listed.map((t: any) => [t.id, t.extensions]))).toEqual({ x1: 2, x2: 1, x3: 0 });
  });
  it("uses tz for local days", async () => {
    expect((await call("day_summary", { date: "2026-12-02" })).data.tasks.map((t: any) => t.id)).toEqual(["late"]);
    expect((await call("day_summary", { date: "2026-12-02", tz: "UTC" })).data.tasks).toEqual([]);
    expect((await call("day_summary", { date: "2026-12-02", tz: "Not/AZone" })).isError).toBe(true);
  });
  it("run_sql rejects writes and escapes", async () => {
    for (const sql of [
      "DELETE FROM tasks", "UPDATE tasks SET title='x'", "INSERT INTO tasks(id) VALUES ('z')", "DROP TABLE tasks",
      "SELECT 1; DELETE FROM tasks", "PRAGMA table_info(tasks)", "ATTACH DATABASE 'x' AS y", "SELECT * FROM main.tasks",
      "SELECT * FROM sqlite_master", "SELECT * FROM pragma_table_info('tasks')", "WITH x AS (DELETE FROM tasks) SELECT 1", "CREATE TABLE z(a)", "SELECT replace(title,'a','b') FROM tasks",
    ]) {
      const r = await call("run_sql", { sql });
      expect(r.isError, sql).toBe(true);
    }
    expect((await SELF.fetch("https://x/api/tasks", { headers: bearer }).then((r) => r.json() as Promise<any>)).tasks).toHaveLength(3);
  });
});
