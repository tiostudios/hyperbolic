import { DurableObject } from "cloudflare:workers";

type LiveEnv = { LIVE: DurableObjectNamespace<LiveHub> };

/** Fan-out of "something changed, pull now" to every connected app. Hibernation API: idle sockets cost nothing. */
export class LiveHub extends DurableObject<LiveEnv> {
  constructor(ctx: DurableObjectState, env: LiveEnv) {
    super(ctx, env);
    // Answered by the runtime without waking the object.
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
      try { ws.send(msg); } catch { /* socket already closing */ }
    }
  }

  webSocketMessage() {}

  // Echoing the peer's code can throw (1005/1006 are not sendable), so always answer with a plain close.
  webSocketClose(ws: WebSocket) {
    ws.close();
  }
}

const hub = (env: LiveEnv) => env.LIVE.get(env.LIVE.idFromName("user"));

/** Caller has already authenticated the request. */
export function live(req: Request, env: LiveEnv) {
  if (req.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response("expected websocket", { status: 426 });
  return hub(env).fetch(req);
}

/** Call after any successful write. Never fails the write: apps fall back to their 60 s poll. `_origin` is reserved for skipping the sender. */
export async function notifyChanged(env: LiveEnv, _origin?: string) {
  try { await hub(env).broadcast(); } catch { /* live push is best-effort */ }
}
