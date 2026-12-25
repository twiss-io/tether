// Tether relay, protocol v1.
//
// Moves bytes between a phone and a Mac that can't reach each other directly. It never sees what
// they say: the phone and Mac run their own end-to-end encrypted handshake inside the relayed socket,
// and the phone checks the Mac's key, so a relay can drop traffic but can't read or change it.
//
//   Mac   → /v1/mac?room=R[&token=T]    control socket; proves it owns the room's key
//   Phone → /v1/phone?room=R             held until the Mac accepts it
//   Mac   → /v1/accept?room=R&session=S  bridged to that phone
//
// One Durable Object per room (one room per Mac).

export interface Env {
  ROOMS: DurableObjectNamespace;
  TOKEN?: string;
}

const ROOM = /^[A-Za-z0-9_-]{22}$/;
const SESSION = /^[A-Za-z0-9_-]{22}$/;
const ACCEPT_WINDOW_MS = 10_000;
const AUTH_WINDOW_MS = 10_000;
const MAX_BUFFER = 64; // messages a phone may send before the Mac accepts it

// No Mac hosting, or no such phone to accept: plain HTTP 404 before any socket opens.
export const CLOSE = { notAccepted: 4408, auth: 4401, replaced: 4409 } as const;

type Attachment =
  | { kind: "ctl"; nonce: string; authed: boolean; at: number }
  | { kind: "phone"; session: string; bridged: boolean; at: number }
  | { kind: "acc"; session: string };

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("Tether relay is running.\n", { headers: { "content-type": "text/plain" } });
    }
    if (!["/v1/mac", "/v1/phone", "/v1/accept"].includes(url.pathname)) return new Response("Not found", { status: 404 });
    if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
    const room = url.searchParams.get("room") ?? "";
    if (!ROOM.test(room)) return new Response("Bad room", { status: 400 });
    if (url.pathname === "/v1/mac" && env.TOKEN && !same(url.searchParams.get("token") ?? "", env.TOKEN)) {
      return new Response("Wrong token", { status: 401 });
    }
    return env.ROOMS.get(env.ROOMS.idFromName(room)).fetch(req);
  },
};

export class Room {
  constructor(private ctx: DurableObjectState, private env: Env) {}

  async fetch(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const room = url.searchParams.get("room")!;
    // The Worker routes by room, so this object only ever sees one; remember it for the auth check.
    if ((await this.ctx.storage.get("room")) === undefined) await this.ctx.storage.put("room", room);
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];

    if (url.pathname === "/v1/mac") {
      const nonce = b64url(crypto.getRandomValues(new Uint8Array(32)));
      this.ctx.acceptWebSocket(server, ["ctl"]);
      server.serializeAttachment({ kind: "ctl", nonce, authed: false, at: Date.now() } satisfies Attachment);
      server.send(JSON.stringify({ t: "challenge", nonce }));
      await this.wake(AUTH_WINDOW_MS);
    } else if (url.pathname === "/v1/phone") {
      const mac = this.mac();
      if (!mac) return new Response("The Mac is offline", { status: 404 });
      const session = b64url(crypto.getRandomValues(new Uint8Array(16)));
      this.ctx.acceptWebSocket(server, ["phone", "s:" + session]);
      server.serializeAttachment({ kind: "phone", session, bridged: false, at: Date.now() } satisfies Attachment);
      mac.send(JSON.stringify({ t: "incoming", session }));
      await this.wake(ACCEPT_WINDOW_MS);
    } else {
      const session = url.searchParams.get("session") ?? "";
      const phone = SESSION.test(session) ? this.partner("s:" + session, "phone") : undefined;
      const att = phone?.deserializeAttachment() as Attachment | undefined;
      if (!phone || att?.kind !== "phone" || att.bridged) return new Response("No such phone", { status: 404 });
      {
        this.ctx.acceptWebSocket(server, ["acc", "s:" + session]);
        server.serializeAttachment({ kind: "acc", session } satisfies Attachment);
        phone.serializeAttachment({ ...att, bridged: true } satisfies Attachment);
        const held = ((await this.ctx.storage.get<(string | ArrayBuffer)[]>("buf:" + session)) ?? []);
        await this.ctx.storage.delete("buf:" + session);
        for (const m of held) server.send(m);
      }
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, msg: string | ArrayBuffer) {
    const att = ws.deserializeAttachment() as Attachment | null;
    if (!att) return;
    if (att.kind === "ctl") return this.control(ws, att, msg);
    const other = this.partner("s:" + att.session, att.kind === "phone" ? "acc" : "phone");
    if (other) { other.send(msg); return; }
    if (att.kind === "phone" && !att.bridged) {
      // The Mac hasn't accepted yet: hold what the phone sends (its handshake hello) until it does.
      const key = "buf:" + att.session;
      const held = (await this.ctx.storage.get<(string | ArrayBuffer)[]>(key)) ?? [];
      if (held.length >= MAX_BUFFER) { ws.close(1009, "Too much before the Mac answered"); return; }
      held.push(msg);
      await this.ctx.storage.put(key, held);
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string) {
    this.finish(ws, code, reason);
  }

  async webSocketError(ws: WebSocket) {
    this.finish(ws, 1011, "Error");
  }

  async alarm() {
    const now = Date.now();
    let next = Infinity;
    for (const ws of this.ctx.getWebSockets()) {
      const att = ws.deserializeAttachment() as Attachment | null;
      if (att?.kind === "phone" && !att.bridged) {
        if (now - att.at >= ACCEPT_WINDOW_MS) { safeClose(ws, CLOSE.notAccepted, "The Mac didn't answer"); void this.ctx.storage.delete("buf:" + att.session); }
        else next = Math.min(next, att.at + ACCEPT_WINDOW_MS);
      }
      if (att?.kind === "ctl" && !att.authed) {
        if (now - att.at >= AUTH_WINDOW_MS) safeClose(ws, CLOSE.auth, "Too slow");
        else next = Math.min(next, att.at + AUTH_WINDOW_MS);
      }
    }
    if (next !== Infinity) await this.ctx.storage.setAlarm(next);
  }

  private async control(ws: WebSocket, att: Extract<Attachment, { kind: "ctl" }>, raw: string | ArrayBuffer) {
    let m: { t?: string; key?: string; sig?: string };
    try { m = JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw)); } catch { return; }
    if (m.t === "ping") { if (att.authed) ws.send(JSON.stringify({ t: "pong" })); return; }
    if (m.t !== "auth" || att.authed) return;
    const room = await this.ctx.storage.get<string>("room");
    const ok = room !== undefined && typeof m.key === "string" && typeof m.sig === "string"
      && await verify(m.key, m.sig, room, att.nonce);
    if (!ok) { safeClose(ws, CLOSE.auth, "Not this room's Mac"); return; }
    // A Mac that reconnects replaces its older control socket.
    for (const other of this.ctx.getWebSockets("ctl")) if (other !== ws) safeClose(other, CLOSE.replaced, "Replaced");
    ws.serializeAttachment({ ...att, authed: true } satisfies Attachment);
    ws.send(JSON.stringify({ t: "ok" }));
  }

  private mac(): WebSocket | undefined {
    return this.ctx.getWebSockets("ctl").find(w => (w.deserializeAttachment() as Attachment | null)?.kind === "ctl"
      && (w.deserializeAttachment() as Extract<Attachment, { kind: "ctl" }>).authed);
  }

  private partner(tag: string, kind: "phone" | "acc"): WebSocket | undefined {
    return this.ctx.getWebSockets(tag).find(w => (w.deserializeAttachment() as Attachment | null)?.kind === kind);
  }

  private finish(ws: WebSocket, code: number, reason: string) {
    const att = ws.deserializeAttachment() as Attachment | null;
    safeClose(ws, code, reason);
    if (!att || att.kind === "ctl") return;
    const other = this.partner("s:" + att.session, att.kind === "phone" ? "acc" : "phone");
    if (other) safeClose(other, code, reason);
    void this.ctx.storage.delete("buf:" + att.session);
  }

  private async wake(inMs: number) {
    const at = Date.now() + inMs;
    const cur = await this.ctx.storage.getAlarm();
    if (cur === null || cur > at) await this.ctx.storage.setAlarm(at);
  }
}

export async function roomId(macKey: Uint8Array): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest("SHA-256", macKey));
  return b64url(h.slice(0, 16));
}

async function verify(keyB64: string, sigB64: string, room: string, nonce: string): Promise<boolean> {
  try {
    const key = unb64url(keyB64), sig = unb64url(sigB64);
    if (key.length !== 32 || sig.length !== 64) return false;
    if ((await roomId(key)) !== room) return false;
    const pub = await crypto.subtle.importKey("raw", key, { name: "Ed25519" }, false, ["verify"]);
    const msg = new TextEncoder().encode(`tether-relay-v1:${room}:${nonce}`);
    return await crypto.subtle.verify({ name: "Ed25519" }, pub, sig, msg);
  } catch {
    return false;
  }
}

function safeClose(ws: WebSocket, code: number, reason: string) {
  const c = code === 1005 || code === 1006 || code === 1015 || code < 1000 ? 1000 : code;
  try { ws.close(c, reason); } catch { /* already closed */ }
}

function same(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

export function b64url(b: Uint8Array): string {
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function unb64url(s: string): Uint8Array {
  const b = atob(s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4));
  return Uint8Array.from(b, c => c.charCodeAt(0));
}
