import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const auth = { Authorization: "Bearer test-token", "Content-Type": "application/json" };
const row = (o: Record<string, unknown> = {}) => ({
  id: "t1", title: "write", estimated_minutes: 25, actual_seconds: 0, status: "queued", comments: "",
  created_at: "2026-12-01T09:00:00.000Z", started_at: null, finished_at: null, deleted_at: null, updated_at: "2026-12-01T09:00:00.000Z", ...o,
});
const put = (tasks: unknown[]) => SELF.fetch("https://x/api/tasks", { method: "PUT", headers: auth, body: JSON.stringify({ tasks }) });
const get = (q = "") => SELF.fetch(`https://x/api/tasks${q}`, { headers: auth }).then((r) => r.json() as Promise<any>);

describe("auth", () => {
  it("health is open", async () => expect((await SELF.fetch("https://x/health")).status).toBe(200));
  it("401 without or with wrong token", async () => {
    expect((await SELF.fetch("https://x/api/tasks")).status).toBe(401);
    expect((await SELF.fetch("https://x/api/tasks", { headers: { Authorization: "Bearer nope" } })).status).toBe(401);
    expect((await SELF.fetch("https://x/api/tasks", { method: "PUT", body: "{}" })).status).toBe(401);
    expect((await SELF.fetch("https://x/mcp", { method: "POST" })).status).toBe(401);
    expect((await SELF.fetch("https://x/wrong/mcp", { method: "POST" })).status).toBe(401);
  });
});

describe("sync", () => {
  it("upserts last-write-wins", async () => {
    expect(((await put([row()]).then((r) => r.json())) as any).applied).toBe(1);
    const newer = row({ title: "new", updated_at: "2026-12-02T09:00:00.000Z" });
    expect(((await put([newer]).then((r) => r.json())) as any).applied).toBe(1);
    const older = row({ title: "old", updated_at: "2026-12-01T10:00:00.000Z" });
    expect(((await put([older]).then((r) => r.json())) as any).applied).toBe(0);
    const { tasks } = await get();
    expect(tasks).toHaveLength(1);
    expect(tasks[0].title).toBe("new");
  });
  it("GET since filters on server sync time and returns soft-deleted", async () => {
    await put([row({ id: "a" })]);
    const { now } = await get();
    await new Promise((r) => setTimeout(r, 5));
    await put([row({ id: "b", updated_at: "2026-12-03T00:00:00.000Z", deleted_at: "2026-12-03T00:00:00.000Z" })]);
    expect((await get()).tasks).toHaveLength(2);
    const r = await get(`?since=${now}`);
    expect(r.tasks.map((t: any) => t.id)).toEqual(["b"]);
    expect(r.tasks[0].deleted_at).not.toBeNull();
    expect(typeof r.now).toBe("string");
  });
  it("first pull since=1970 works, updated_at is stored verbatim, empty updated_at is 400", async () => {
    const t = row({ updated_at: "2026-12-01T09:00:00.123Z" });
    const r = (await put([t]).then((x) => x.json())) as any;
    expect(Date.parse(r.now)).toBeGreaterThan(Date.parse(t.updated_at));
    const pulled = await get("?since=1970-01-01T00:00:00.000Z");
    expect(pulled.tasks).toHaveLength(1);
    expect(pulled.tasks[0].updated_at).toBe("2026-12-01T09:00:00.123Z");
    expect((await put([row({ id: "e", updated_at: "" })])).status).toBe(400);
  });
  it("a late-uploaded row with an old updated_at is still pulled after the client's last now", async () => {
    const first = await get("?since=");
    await new Promise((r) => setTimeout(r, 5));
    await put([row({ id: "late", updated_at: "2020-01-01T00:00:00.000Z" })]);
    const next = await get(`?since=${first.now}`);
    expect(next.tasks.map((t: any) => t.id)).toEqual(["late"]);
    expect(next.tasks[0]).not.toHaveProperty("synced_at");
    expect((await get(`?since=${next.now}`)).tasks).toEqual([]);
  });
  it("check_in_minutes round-trips, defaults to null, and is validated", async () => {
    await put([row({ id: "c1", check_in_minutes: 15 }), row({ id: "c2" })]);
    const { tasks } = await get();
    const by = Object.fromEntries(tasks.map((t: any) => [t.id, t]));
    expect(by.c1.check_in_minutes).toBe(15);
    expect(by.c2.check_in_minutes).toBeNull();
    await put([row({ id: "c1", check_in_minutes: null, updated_at: "2026-12-02T00:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "c1").check_in_minutes).toBeNull();
    for (const bad of [0, 121, 2.5, "10"]) expect((await put([row({ check_in_minutes: bad })])).status).toBe(400);
    expect((await put([row({ id: "c3", check_in_minutes: 1 }), row({ id: "c4", check_in_minutes: 120 })])).status).toBe(200);
  });
  it("planned_start round-trips, defaults to null, and is validated", async () => {
    await put([row({ id: "p1", planned_start: "2026-12-13T15:30:00.000Z" }), row({ id: "p2" })]);
    const by = Object.fromEntries((await get()).tasks.map((t: any) => [t.id, t]));
    expect(by.p1.planned_start).toBe("2026-12-13T15:30:00.000Z");
    expect(by.p2.planned_start).toBeNull();
    await put([row({ id: "p1", planned_start: null, updated_at: "2026-12-02T00:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "p1").planned_start).toBeNull();
    for (const bad of ["15:30", "2026-12-13 15:30:00", 1765639800000, ""]) expect((await put([row({ planned_start: bad })])).status).toBe(400);
  });
  it("planned_minutes round-trips, defaults to null, and is validated", async () => {
    await put([row({ id: "m1", estimated_minutes: 83, planned_minutes: 30 }), row({ id: "m2" })]);
    const by = Object.fromEntries((await get()).tasks.map((t: any) => [t.id, t]));
    expect([by.m1.planned_minutes, by.m1.estimated_minutes]).toEqual([30, 83]);
    expect(by.m2.planned_minutes).toBeNull();
    for (const bad of [0, 1441, 2.5, "30", -1]) expect((await put([row({ planned_minutes: bad })])).status).toBe(400);
    expect((await put([row({ id: "m3", planned_minutes: 1 }), row({ id: "m4", planned_minutes: 1440 })])).status).toBe(200);
  });
  it("backlog round-trips, defaults to 0 for old clients, and is validated", async () => {
    await put([row({ id: "b1", backlog: 1 }), row({ id: "b2" }), row({ id: "b3", backlog: null })]);
    const by = Object.fromEntries((await get()).tasks.map((t: any) => [t.id, t]));
    expect([by.b1.backlog, by.b2.backlog, by.b3.backlog]).toEqual([1, 0, 0]);
    await put([row({ id: "b1", backlog: 0, updated_at: "2026-12-02T09:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "b1").backlog).toBe(0);
    await put([row({ id: "b1", backlog: 1, updated_at: "2026-12-01T10:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "b1").backlog).toBe(0);
    for (const bad of [2, -1, true, "1", 0.5]) expect((await put([row({ backlog: bad })])).status).toBe(400);
  });
  it("extensions round-trips, defaults to 0 for old clients, keeps the count on rows without it, and is validated", async () => {
    await put([row({ id: "e1", extensions: 3 }), row({ id: "e2" }), row({ id: "e3", extensions: null })]);
    const by = Object.fromEntries((await get()).tasks.map((t: any) => [t.id, t]));
    expect([by.e1.extensions, by.e2.extensions, by.e3.extensions]).toEqual([3, 0, 0]);
    await put([row({ id: "e1", title: "old client", updated_at: "2026-12-02T09:00:00.000Z" })]);
    const kept = (await get()).tasks.find((t: any) => t.id === "e1");
    expect([kept.title, kept.extensions]).toEqual(["old client", 3]);
    await put([row({ id: "e1", extensions: 4, updated_at: "2026-12-03T09:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "e1").extensions).toBe(4);
    await put([row({ id: "e1", extensions: 9, updated_at: "2026-12-01T10:00:00.000Z" })]);
    expect((await get()).tasks.find((t: any) => t.id === "e1").extensions).toBe(4);
    for (const bad of [-1, 1001, 1.5, "2", true]) expect((await put([row({ extensions: bad })])).status).toBe(400);
    expect((await put([row({ id: "e4", extensions: 0 }), row({ id: "e5", extensions: 1000 })])).status).toBe(200);
  });
  it("400 on bad input", async () => {
    expect((await put([row({ status: "bogus" })])).status).toBe(400);
    expect((await put([row({ updated_at: "yesterday" })])).status).toBe(400);
    expect((await put([row({ estimated_minutes: -1 })])).status).toBe(400);
    expect((await put(Array.from({ length: 501 }, (_, i) => row({ id: `x${i}` })))).status).toBe(400);
    expect((await SELF.fetch("https://x/api/tasks", { method: "PUT", headers: auth, body: "nope" })).status).toBe(400);
    expect((await SELF.fetch("https://x/api/tasks?since=junk", { headers: auth })).status).toBe(400);
  });
});
