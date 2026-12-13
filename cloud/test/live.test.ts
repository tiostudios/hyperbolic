import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const auth = { Authorization: "Bearer test-token" };
const row = (o: Record<string, unknown> = {}) => ({
  id: "t1", title: "write", estimated_minutes: 25, actual_seconds: 0, status: "queued", comments: "",
  created_at: "2026-12-01T09:00:00.000Z", started_at: null, finished_at: null, deleted_at: null, updated_at: "2026-12-01T09:00:00.000Z", ...o,
});
const put = (tasks: unknown[]) => SELF.fetch("https://x/api/tasks", { method: "PUT", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify({ tasks }) });

async function connect() {
  const res = await SELF.fetch("https://x/live", { headers: { ...auth, Upgrade: "websocket" } });
  expect(res.status).toBe(101);
  const ws = res.webSocket!;
  const got: string[] = [];
  ws.addEventListener("message", (e) => { got.push(e.data as string); });
  ws.accept();
  return { ws, got };
}
const settle = () => new Promise((r) => setTimeout(r, 50));

describe("live", () => {
  it("401 without or with wrong token, token in query is ignored", async () => {
    const up = { Upgrade: "websocket" };
    expect((await SELF.fetch("https://x/live", { headers: up })).status).toBe(401);
    expect((await SELF.fetch("https://x/live", { headers: { ...up, Authorization: "Bearer nope" } })).status).toBe(401);
    expect((await SELF.fetch("https://x/live?token=test-token", { headers: up })).status).toBe(401);
  });

  it("426 without upgrade", async () => expect((await SELF.fetch("https://x/live", { headers: auth })).status).toBe(426));

  it("answers ping with pong", async () => {
    const { ws, got } = await connect();
    ws.send("ping");
    await settle();
    expect(got).toEqual(["pong"]);
    ws.close();
  });

  it("broadcasts changed when a PUT applies rows, not when it applies none", async () => {
    const a = await connect();
    const b = await connect();
    expect(((await put([row()]).then((r) => r.json())) as any).applied).toBe(1);
    await settle();
    for (const { got } of [a, b]) {
      expect(got).toHaveLength(1);
      const m = JSON.parse(got[0]);
      expect(m.type).toBe("changed");
      expect(Date.parse(m.at)).not.toBeNaN();
    }
    expect(((await put([row()]).then((r) => r.json())) as any).applied).toBe(0);
    await put([]);
    await settle();
    expect(a.got).toHaveLength(1);
    a.ws.close(); b.ws.close();
  });
});
