// Ретранслятор «Пульт Claude»: ПК и телефон выходят сюда по WebSocket, комната = один ПК.
// Ретранслятор только пересылает шифр (сквозное шифрование делают ПК и телефон), содержимое не видит.
import { DurableObject } from "cloudflare:workers";

const ROOM_RE = /^[A-Za-z0-9_-]{22,64}$/;
const MAX_PHONES = 8;
const MAX_FRAME = 1024 * 1024;       // предел кадра Cloudflare — 1 МиБ
const PHONE_RATE = 120;              // кадров в минуту с одного телефона

async function sha256(s) {
  const h = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function eq(a, b) {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

export default {
  async fetch(req, env) {
    const u = new URL(req.url);
    if (u.pathname === "/" || u.pathname === "/health") return new Response("ok");
    const m = u.pathname.match(/^\/v1\/(pc|ph)\/([^/]+)$/);
    if (!m || !ROOM_RE.test(m[2])) return new Response("not found", { status: 404 });
    if (req.headers.get("Upgrade") !== "websocket") return new Response("need websocket", { status: 426 });
    const stub = env.ROOMS.get(env.ROOMS.idFromName(m[2]));
    return stub.fetch(req);
  },
};

export class Room extends DurableObject {
  async fetch(req) {
    const u = new URL(req.url);
    const role = u.pathname.split("/")[2];
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);

    if (role === "pc") {
      // ПК занимает комнату своим секретом при первом входе; дальше только с ним
      const key = req.headers.get("X-Pc-Key") || u.searchParams.get("key") || "";
      if (key.length < 32) return new Response("bad key", { status: 401 });
      const h = await sha256(key);
      const saved = await this.ctx.storage.get("pc");
      if (saved && !eq(saved, h)) return new Response("room taken", { status: 403 });
      if (!saved) await this.ctx.storage.put("pc", h);
      for (const old of this.ctx.getWebSockets("pc")) old.close(4000, "replaced");
      this.ctx.acceptWebSocket(server, ["pc"]);
      server.serializeAttachment({ role: "pc" });
      server.send(JSON.stringify({ t: "hello", phones: this.phones().map((w) => w.deserializeAttachment().sid) }));
      this.toPhones({ t: "pc", on: true });
    } else {
      if (!(await this.ctx.storage.get("pc"))) return new Response("no such pc", { status: 404 });
      if (this.phones().length >= MAX_PHONES) return new Response("busy", { status: 429 });
      const sid = crypto.randomUUID().replaceAll("-", "").slice(0, 16);
      this.ctx.acceptWebSocket(server, ["ph", "ph:" + sid]);
      server.serializeAttachment({ role: "ph", sid, win: 0, n: 0 });
      server.send(JSON.stringify({ t: "hello", sid, pc: this.ctx.getWebSockets("pc").length > 0 }));
      this.toPc({ t: "open", sid });
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  phones() {
    return this.ctx.getWebSockets("ph");
  }

  toPc(obj) {
    for (const w of this.ctx.getWebSockets("pc")) try { w.send(JSON.stringify(obj)); } catch {}
  }

  toPhones(obj) {
    for (const w of this.phones()) try { w.send(JSON.stringify(obj)); } catch {}
  }

  async webSocketMessage(ws, msg) {
    if (typeof msg !== "string" || msg.length > MAX_FRAME) return ws.close(1009, "too big");
    const a = ws.deserializeAttachment();
    if (a.role === "ph") {
      const minute = Math.floor(Date.now() / 60000);
      if (a.win !== minute) { a.win = minute; a.n = 0; }
      if (++a.n > PHONE_RATE) return ws.close(4029, "rate");
      ws.serializeAttachment(a);
      if (msg === "ping") return ws.send("pong");
      this.toPc({ t: "m", sid: a.sid, d: msg });
      return;
    }
    if (msg === "ping") return ws.send("pong");
    let o;
    try { o = JSON.parse(msg); } catch { return; }
    if (o.t === "kick" && o.sid) {
      for (const w of this.ctx.getWebSockets("ph:" + o.sid)) w.close(4003, "kicked");
      return;
    }
    if (typeof o.d !== "string") return;
    const targets = o.sid === "*" ? this.phones() : this.ctx.getWebSockets("ph:" + o.sid);
    for (const w of targets) try { w.send(o.d); } catch {}
  }

  async webSocketClose(ws) {
    const a = ws.deserializeAttachment() || {};
    if (a.role === "ph") this.toPc({ t: "close", sid: a.sid });
    else if (this.ctx.getWebSockets("pc").filter((w) => w !== ws).length === 0) this.toPhones({ t: "pc", on: false });
  }

  async webSocketError(ws) {
    return this.webSocketClose(ws);
  }
}
