import { applyD1Migrations } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { beforeEach } from "vitest";

beforeEach(async () => {
  await applyD1Migrations(env.DB, (env as any).MIGRATIONS);
  await env.DB.exec("DELETE FROM tasks");
});
