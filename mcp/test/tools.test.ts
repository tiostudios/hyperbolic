import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import Database from "better-sqlite3";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { AddressInfo } from "node:net";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { createServer, openDb } from "../src/tools.js";
import { startHttp } from "../src/main.js";

const dir = mkdtempSync(join(tmpdir(), "interval-mcp-"));
const path = join(dir, "intervals.sqlite");
const at = (day: number, h: number) => new Date(2026, 11, day, h).toISOString(); // local time
const day = (d: number) => `2026-12-${String(d).padStart(2, "0")}`;

const SCHEMA = `CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT, estimated_minutes INTEGER, actual_seconds INTEGER,
  status TEXT, comments TEXT, created_at TEXT, started_at TEXT, finished_at TEXT, deleted_at TEXT); ALTER TABLE tasks ADD COLUMN planned_minutes INTEGER; PRAGMA user_version=5;`;

let client: Client;
let http: Awaited<ReturnType<typeof startHttp>>;
let url: URL;

const call = async (name: string, args: Record<string, unknown> = {}) => {
  const r = await client.callTool({ name, arguments: args });
  return { isError: r.isError, data: JSON.parse((r.content as { text: string }[])[0].text) };
};

before(async () => {
  const w = new Database(path);
  w.pragma("journal_mode = WAL");
  w.exec(SCHEMA);
  const ins = w.prepare("INSERT INTO tasks(id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at,finished_at,deleted_at) VALUES (?,?,?,?,?,?,?,?,?,?)");
  // [id, title, est, actual_s, status, comments, created, started, finished, deleted]
  ins.run("a", "Write spec", 30, 45 * 60, "done", "went long", at(10, 8), at(10, 9), at(10, 10), null);
  ins.run("b", "Email triage", 20, 10 * 60, "done", null, at(10, 8), at(10, 11), at(10, 11), null);
  ins.run("c", "Gym", 60, 0, "not_done", null, at(10, 8), null, at(10, 18), null);
  ins.run("d", "Deleted task", 10, 600, "done", null, at(10, 8), at(10, 12), at(10, 12), at(10, 13));
  ins.run("e", "Old work", 30, 30 * 60, "done", null, at(1, 8), at(1, 9), at(1, 10), null);
  ins.run("f", "Next up", 25, null, "queued", null, at(11, 8), null, null, null);
  ins.run("g", "Doing now", 15, 120, "running", null, at(11, 7), at(11, 9), null, null);
  w.exec("UPDATE tasks SET planned_minutes = 15 WHERE id = 'a'"); // planned 15, kept pressing +30 to 30; b has no plan (old row)
  w.close();

  const db = openDb(path);
  const [ct, st] = InMemoryTransport.createLinkedPair();
  await createServer(db).connect(st);
  client = new Client({ name: "t", version: "0" });
  await client.connect(ct);
  http = await startHttp(db, "secret", 0);
  url = new URL(`http://127.0.0.1:${(http.address() as AddressInfo).port}/mcp`);
});

after(() => { http.close(); rmSync(dir, { recursive: true }); });

test("lists exactly the five tools", async () => {
  const names = (await client.listTools()).tools.map((t) => t.name).sort();
  assert.deepEqual(names, ["day_summary", "estimate_accuracy", "get_queue", "list_tasks", "run_sql"]);
});

test("list_tasks hides deleted, filters by day, status, search, limit", async () => {
  const d10 = await call("list_tasks", { from: day(10), to: day(10) });
  assert.deepEqual(d10.data.map((t: { id: string }) => t.id).sort(), ["a", "b", "c"]);
  assert.equal((await call("list_tasks", { status: "queued" })).data[0].id, "f");
  assert.equal((await call("list_tasks", { search: "went long" })).data[0].id, "a");
  assert.equal((await call("list_tasks", { search: "100%" })).data.length, 0);
  assert.equal((await call("list_tasks", { limit: 2 })).data.length, 2);
});

test("day_summary totals focus minutes and counts", async () => {
  const { data } = await call("day_summary", { date: day(10) });
  assert.equal(data.total_focus_minutes, 55);
  assert.equal(data.done, 2);
  assert.equal(data.not_done, 1);
  assert.equal(data.tasks.length, 3);
});

test("estimate_accuracy computes per-task and mean ratio", async () => {
  const { data } = await call("estimate_accuracy", { from: day(10), to: day(10) });
  assert.equal(data.count, 2);
  // a: worked 45 / planned 15 (not the extended 30); b: no plan, falls back to estimated 20
  assert.deepEqual(data.tasks.map((t: { ratio: number }) => t.ratio), [3, 0.5]);
  assert.deepEqual(data.tasks.map((t: { planned_minutes: number; extended_minutes: number }) => [t.planned_minutes, t.extended_minutes]), [[15, 15], [20, 0]]);
  assert.equal(data.mean_ratio, 1.75);
  assert.equal((await call("list_tasks", { search: "went long" })).data[0].planned_minutes, 15);
});

test("get_queue orders running, then queued", async () => {
  const { data } = await call("get_queue");
  assert.deepEqual(data.map((t: { id: string }) => t.id), ["g", "f"]);
});

test("run_sql runs SELECT, hides deleted rows, caps rows", async () => {
  const r = await call("run_sql", { sql: "SELECT count(*) AS n FROM tasks" });
  assert.equal(r.data.rows[0].n, 6);
  const big = await call("run_sql", { sql: "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x<2000) SELECT x FROM c" });
  assert.equal(big.data.rows.length, 500);
  assert.equal(big.data.truncated, true);
});

test("run_sql rejects writes, ATTACH, PRAGMA, multi-statement, main.tasks", async () => {
  for (const sql of [
    "INSERT INTO tasks(id) VALUES ('x')",
    "DELETE FROM tasks",
    "UPDATE tasks SET title='x'",
    "ATTACH DATABASE '/tmp/x.db' AS x",
    "PRAGMA journal_mode=DELETE",
    "PRAGMA user_version=9",
    "SELECT 1; DELETE FROM tasks",
    "SELECT * FROM main.tasks",
    "WITH x AS (SELECT 1) DELETE FROM tasks",
  ]) {
    const r = await call("run_sql", { sql });
    assert.equal(r.isError, true, sql);
  }
  assert.equal((await call("run_sql", { sql: "SELECT count(*) AS n FROM tasks" })).data.rows[0].n, 6);
});

test("db handle is read-only at the driver level", () => {
  const db = openDb(path);
  assert.throws(() => db.exec("DELETE FROM main.tasks"), /readonly/i);
  db.close();
});

test("HTTP rejects missing and wrong token, accepts the right one", async () => {
  const post = (h: Record<string, string>) => fetch(url, { method: "POST", headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...h }, body: "{}" });
  assert.equal((await post({})).status, 401);
  assert.equal((await post({ authorization: "Bearer nope" })).status, 401);
  const c = new Client({ name: "t", version: "0" });
  await c.connect(new StreamableHTTPClientTransport(url, { requestInit: { headers: { authorization: "Bearer secret" } } }));
  const r = await c.callTool({ name: "get_queue", arguments: {} });
  assert.equal(JSON.parse((r.content as { text: string }[])[0].text).length, 2);
  await c.close();
});

test("HTTP accepts the token as a path segment, rejects a wrong one", async () => {
  const at = (p: string, h: Record<string, string> = {}) => fetch(new URL(p, url), { method: "POST", headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...h }, body: "{}" });
  assert.equal((await at("/wrong/mcp")).status, 404);
  assert.equal((await at("/secret/mcp/x")).status, 404);
  assert.equal((await at("/secret/mcp", { authorization: "Bearer nope" })).status !== 404, true);
  const c = new Client({ name: "t", version: "0" });
  await c.connect(new StreamableHTTPClientTransport(new URL("/secret/mcp", url)));
  const r = await c.callTool({ name: "get_queue", arguments: {} });
  assert.equal(JSON.parse((r.content as { text: string }[])[0].text).length, 2);
  await c.close();
});

test("HTTP refuses to start without a token", () => {
  assert.throws(() => startHttp(openDb(path), undefined, 0), /INTERVAL_MCP_TOKEN/);
});
