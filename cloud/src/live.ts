import { DurableObject } from "cloudflare:workers";

type LiveEnv = { LIVE: DurableObjectNamespace<LiveHub> };

export class LiveHub extends DurableObject<LiveEnv> {
  constructor(ctx: DurableObjectState, env: LiveEnv) {
    super(ctx, env);
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(): Promise<Response> {
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  broadcast() {
    const msg = JSON.stringify({ type: "changed", at: new Date().toISOString() });
    for (const ws of this.ctx.getWebSockets()) {
      try { ws.send(msg); } catch {}
    }
  }

  webSocketMessage() {}

  webSocketClose(ws: WebSocket) {
    ws.close();
  }
}

const hub = (env: LiveEnv) => env.LIVE.get(env.LIVE.idFromName("user"));

export function live(req: Request, env: LiveEnv) {
  if (req.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response("expected websocket", { status: 426 });
  return hub(env).fetch(req);
}

export async function notifyChanged(env: LiveEnv, _origin?: string) {
  try { await hub(env).broadcast(); } catch {}
}
