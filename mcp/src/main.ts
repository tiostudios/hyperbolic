#!/usr/bin/env node
import { createServer as createHttp } from "node:http";
import { createHash, timingSafeEqual } from "node:crypto";
import { pathToFileURL } from "node:url";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import type Database from "better-sqlite3";
import { createServer, openDb } from "./tools.js";

export function startHttp(db: Database.Database, token: string | undefined, port: number) {
  if (!token) throw new Error("INTERVAL_MCP_TOKEN is required for HTTP mode");
  // Hash first so the compare is constant-time and length-independent.
  const digest = (v: string) => createHash("sha256").update(v).digest();
  const want = digest(token);
  const same = (v: string) => timingSafeEqual(digest(v), want);
  const srv = createHttp(async (req, res) => {
    // Two accepted forms: `Authorization: Bearer <token>` on /mcp, or the token as a path
    // segment (/<token>/mcp) for connector UIs with no header field. Never log req.url.
    const path = req.url?.split("?")[0] ?? "";
    const auth = req.headers.authorization ?? "";
    if (path === "/mcp") {
      if (!auth.startsWith("Bearer ") || !same(auth.slice(7))) {
        res.writeHead(401, { "WWW-Authenticate": "Bearer" }).end("unauthorized");
        return;
      }
    } else if (!(path.startsWith("/") && path.endsWith("/mcp") && same(path.slice(1, -4)))) {
      res.writeHead(404).end();
      return;
    }
    // Stateless: a fresh server+transport per request, nothing to leak between callers.
    const mcp: McpServer = createServer(db);
    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined });
    res.on("close", () => { transport.close(); mcp.close(); });
    try {
      await mcp.connect(transport);
      await transport.handleRequest(req, res);
    } catch {
      if (!res.headersSent) res.writeHead(500).end("internal error");
    }
  });
  return new Promise<typeof srv>((ok, fail) => srv.once("error", fail).listen(port, "127.0.0.1", () => ok(srv)));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const db = openDb();
  if (process.argv.includes("--http")) {
    const port = Number(process.env.INTERVAL_MCP_PORT || 8765);
    await startHttp(db, process.env.INTERVAL_MCP_TOKEN, port);
    console.error(`interval-mcp listening on 127.0.0.1:${port} (/mcp with bearer, or /<token>/mcp)`);
  } else {
    await createServer(db).connect(new StdioServerTransport());
  }
}
