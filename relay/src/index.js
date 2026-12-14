// Ретранслятор «Пульт Claude»: ПК и телефон выходят сюда по WebSocket, комната = один ПК.
// Ретранслятор только пересылает шифр (сквозное шифрование делают ПК и телефон), содержимое не видит.
import { DurableObject } from "cloudflare:workers";

const ROOM_RE = /^[A-Za-z0-9_-]{22,64}$/;
const MAX_PHONES = 8;
const PHONE_IDLE = 60 * 1000;         // приложение шлёт ping раз в 15 с; молчит минуту — соединение брошено
const MAX_FRAME = 1024 * 1024;       // предел кадра Cloudflare — 1 МиБ
const PHONE_RATE = 600;              // кадров в минуту с одного телефона (600 × 480 КБ ≈ 280 МБ/мин — хватает на видео)
const CODE_TTL = 10 * 60 * 1000;     // код входа живёт 10 минут
const CODE_MAX = 4096;
const PUSH_RATE = 200;               // уведомлений в час с одного ПК

let jwtCache = { t: 0, v: "" };
async function apnsJwt(env) {
  const now = Math.floor(Date.now() / 1000);
  if (jwtCache.v && now - jwtCache.t < 2400) return jwtCache.v;
  const b64u = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const enc = (o) => b64u(new TextEncoder().encode(JSON.stringify(o)));
  const der = Uint8Array.from(atob(env.APNS_P8.replace(/-----[^-]+-----|\s/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const head = enc({ alg: "ES256", kid: env.APNS_KEY_ID }) + "." + enc({ iss: env.APNS_TEAM, iat: now });
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head));
  jwtCache = { t: now, v: head + "." + b64u(sig) };
  return jwtCache.v;
}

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
    // Вход по короткому коду: ПК кладёт зашифрованную ссылку сопряжения под хэшем кода, телефон забирает один раз.
    if (u.pathname.startsWith("/v1/ref/")) return env.REFS.get(env.REFS.idFromName("ref")).fetch(req);
    const c = u.pathname.match(/^\/v1\/code\/([0-9a-f]{64})$/);
    if (c) {
      if (req.method !== "GET" && req.method !== "PUT") return new Response("method", { status: 405 });
      return env.ROOMS.get(env.ROOMS.idFromName("code:" + c[1])).fetch(req);
    }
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
    if (u.pathname.startsWith("/v1/code/")) return this.code(req);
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
      // Брошенные соединения (телефон уснул, сменил сеть) занимают места — закрываем их сами
      const now = Date.now(), alive = [];
      for (const w of this.phones()) {
        const a = w.deserializeAttachment() || {};
        if (now - (a.seen || 0) > PHONE_IDLE) this.dropPhone(w, a);
        else alive.push({ w, a });
      }
      if (alive.length >= MAX_PHONES) {                 // мест всё равно нет — уступает самое давно молчащее
        alive.sort((x, y) => x.a.seen - y.a.seen);
        this.dropPhone(alive[0].w, alive[0].a);
        this.toPc({ t: "full" });
      }
      const sid = crypto.randomUUID().replaceAll("-", "").slice(0, 16);
      this.ctx.acceptWebSocket(server, ["ph", "ph:" + sid]);
      server.serializeAttachment({ role: "ph", sid, win: 0, n: 0, seen: now });
      server.send(JSON.stringify({ t: "hello", sid, pc: this.ctx.getWebSockets("pc").length > 0 }));
      this.toPc({ t: "open", sid });
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  async code(req) {
    const now = Date.now();
    const saved = await this.ctx.storage.get("code");
    if (req.method === "PUT") {
      const body = await req.text();
      if (body.length < 16 || body.length > CODE_MAX || !/^[A-Za-z0-9_-]+$/.test(body)) return new Response("bad", { status: 400 });
      if (saved && saved.until > now) return new Response("exists", { status: 409 });
      await this.ctx.storage.put("code", { d: body, until: now + CODE_TTL });
      await this.ctx.storage.setAlarm(now + CODE_TTL);
      return new Response("ok");
    }
    if (!saved || saved.until <= now) return new Response("no code", { status: 404 });
    await this.ctx.storage.deleteAll();                 // одноразовый
    return new Response(saved.d, { headers: { "Cache-Control": "no-store" } });
  }

  // Push на телефоны (APNs). Шлёт только ПК своей комнаты, не чаще PUSH_RATE в час.
  async push(ws, o) {
    const env = this.env;
    if (!env.APNS_P8 || !env.APNS_KEY_ID || !env.APNS_TEAM) return ws.send(JSON.stringify({ t: "pushr", err: "apns not configured" }));
    const hour = Math.floor(Date.now() / 3600000);
    if (this.pushHour !== hour) { this.pushHour = hour; this.pushN = 0; }
    if (++this.pushN > PUSH_RATE) return;
    const toks = (Array.isArray(o.tok) ? o.tok : []).filter((t) => typeof t === "string" && /^[0-9a-f]{32,200}$/.test(t)).slice(0, MAX_PHONES);
    const title = String(o.title || "Пульт").slice(0, 100);
    const body = String(o.body || "").slice(0, 200);
    const chat = String(o.chat || "").slice(0, 100);
    const cat = o.cat === "VYBOR" ? "VYBOR" : "CHAT";
    const aps = { alert: { title, body }, "thread-id": chat || "pult", category: chat ? cat : undefined };
    if (o.quiet) aps["interruption-level"] = "passive";      // тихие часы: в центр уведомлений без звука
    else aps.sound = "default";
    if (Number.isInteger(o.badge) && o.badge >= 0) aps.badge = Math.min(o.badge, 99);   // цифра на значке
    const enc = typeof o.enc === "string" && o.enc.length <= 2500 ? o.enc : "";   // шифр названия и текста — читает только телефон
    if (enc) aps["mutable-content"] = 1;
    const payload = JSON.stringify({ aps, chat, enc: enc || undefined });
    const jwt = await apnsJwt(env);
    const gone = [], err = [];
    await Promise.all(toks.map(async (tok) => {
      const r = await fetch("https://api.push.apple.com/3/device/" + tok, {
        method: "POST",
        headers: { authorization: "bearer " + jwt, "apns-topic": env.APNS_TOPIC || "ua.pultclaude.app",
                   "apns-push-type": "alert", "apns-priority": "10", "content-type": "application/json",
                   ...(/^[\w-]{1,64}$/.test(chat) ? { "apns-collapse-id": chat } : {}) },   // новое по чату заменяет старое
        body: payload,
      });
      if (r.status === 200) return;
      const reason = ((await r.json().catch(() => ({}))).reason) || String(r.status);
      if (r.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered") gone.push(tok);
      else err.push(reason);
    }));
    ws.send(JSON.stringify({ t: "pushr", gone, err: err.join(",") }));
  }

  async alarm() {
    await this.ctx.storage.deleteAll();
  }

  phones() {
    return this.ctx.getWebSockets("ph").filter((w) => w.readyState === 1);   // закрываемые места не занимают
  }

  dropPhone(w, a) {
    try { w.close(4008, "idle"); } catch {}
    this.toPc({ t: "close", sid: a.sid });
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
      a.seen = Date.now();
      ws.serializeAttachment(a);
      if (msg === "ping") return ws.send("pong");
      this.toPc({ t: "m", sid: a.sid, d: msg });
      return;
    }
    if (msg === "ping") return ws.send("pong");
    let o;
    try { o = JSON.parse(msg); } catch { return; }
    if (o.t === "push") return this.push(ws, o).catch((e) => ws.send(JSON.stringify({ t: "pushr", err: "relay: " + e })));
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

// ---------- Код друга ----------
// Друг вводит код пригласившего → получает код скидки 50% (Offer Code из App Store Connect, пул загружает админ).
// Пригласивший получает такой же код, когда друг реально оплатил подписку (проверка через App Store Server API).
const UID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const REF_ABC = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const BUNDLE = "ua.pultclaude.app";
const PRODUCT = "ua.pultclaude.pro.monthly";

let iapJwtCache = { t: 0, v: "" };
async function iapJwt(env) {
  const now = Math.floor(Date.now() / 1000);
  if (iapJwtCache.v && now - iapJwtCache.t < 1500) return iapJwtCache.v;
  const b64u = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const enc = (o) => b64u(new TextEncoder().encode(JSON.stringify(o)));
  const der = Uint8Array.from(atob(env.IAP_P8.replace(/-----[^-]+-----|\s/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const head = enc({ alg: "ES256", kid: env.IAP_KEY_ID, typ: "JWT" }) +
    "." + enc({ iss: env.IAP_ISSUER, iat: now, exp: now + 1800, aud: "appstoreconnect-v1", bid: BUNDLE });
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head));
  iapJwtCache = { t: now, v: head + "." + b64u(sig) };
  return iapJwtCache.v;
}

// Сделка у Apple: сначала боевой сервер, потом песочница (TestFlight).
async function appleTx(env, tx) {
  const jwt = await iapJwt(env);
  for (const host of ["api.storekit.itunes.apple.com", "api.storekit-sandbox.itunes.apple.com"]) {
    const r = await fetch(`https://${host}/inApps/v1/transactions/${tx}`, { headers: { authorization: "Bearer " + jwt } });
    if (r.status === 404 || r.status === 401) continue;  // 401: боевой ещё не знает приложение до выхода
    if (!r.ok) throw new Error("apple " + r.status);
    const jws = (await r.json()).signedTransactionInfo || "";
    const p = jws.split(".")[1] || "";
    return JSON.parse(atob(p.replace(/-/g, "+").replace(/_/g, "/")));
  }
  return null;
}

function json(o, status = 200) {
  return new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
}

export class Ref extends DurableObject {
  async fetch(req) {
    const u = new URL(req.url);
    if (req.method !== "POST") return json({ error: "method" }, 405);
    let b;
    try { b = await req.json(); } catch { return json({ error: "bad json" }, 400); }
    if (u.pathname === "/v1/ref/pool") return this.pool(req, b);
    const uid = String(b.uid || "").toLowerCase();
    if (!UID_RE.test(uid)) return json({ error: "uid" }, 400);
    const me = await this.user(uid);
    if (u.pathname === "/v1/ref/redeem") return this.redeem(uid, me, String(b.code || "").toUpperCase().trim());
    if (u.pathname === "/v1/ref/paid") return this.paid(uid, me, String(b.tx || ""));
    await this.fill(uid, me);
    return json(this.view(me));
  }

  view(me) {
    return { code: me.code, friend: !!me.by, invited: me.invited || 0, paidFriends: me.paidFriends || 0,
             rewards: me.rewards || [], waiting: me.pend || 0 };
  }

  async user(uid) {
    let me = await this.ctx.storage.get("u:" + uid);
    if (me) return me;
    let code;
    do {
      code = Array.from(crypto.getRandomValues(new Uint8Array(6)), (x) => REF_ABC[x % REF_ABC.length]).join("");
    } while (await this.ctx.storage.get("c:" + code));
    me = { code, by: null, invited: 0, paidFriends: 0, rewards: [], pend: 0, paid: false };
    await this.ctx.storage.put({ ["u:" + uid]: me, ["c:" + code]: uid });
    return me;
  }

  // Раздать коды скидки из пула тем, кто их ждёт.
  async fill(uid, me) {
    if (!me.pend) return;
    const pool = (await this.ctx.storage.get("pool")) || [];
    let changed = false;
    while (me.pend > 0 && pool.length) {
      me.rewards.push({ code: pool.shift(), at: Date.now() });
      me.pend--; changed = true;
    }
    if (changed) await this.ctx.storage.put({ pool, ["u:" + uid]: me });
  }

  async redeem(uid, me, code) {
    if (me.by) return json({ error: "Код друга уже введён" }, 409);
    if (!/^[A-Z0-9]{6}$/.test(code)) return json({ error: "Такого кода нет" }, 404);
    const owner = await this.ctx.storage.get("c:" + code);
    if (!owner) return json({ error: "Такого кода нет" }, 404);
    if (owner === uid) return json({ error: "Это твой собственный код" }, 400);
    const inv = await this.ctx.storage.get("u:" + owner);
    if (inv.by === uid) return json({ error: "Этот друг уже по твоему коду" }, 400);
    me.by = owner; me.pend = (me.pend || 0) + 1;
    inv.invited = (inv.invited || 0) + 1;
    await this.ctx.storage.put({ ["u:" + uid]: me, ["u:" + owner]: inv });
    await this.fill(uid, me);
    return json(this.view(me));
  }

  // Друг оплатил: проверяем сделку у Apple, пригласивший получает скидку.
  async paid(uid, me, tx) {
    if (!me.by || me.paid) return json(this.view(me));
    if (!/^[0-9]{1,30}$/.test(tx)) return json({ error: "tx" }, 400);
    const env = this.env;
    if (!env.IAP_P8 || !env.IAP_KEY_ID || !env.IAP_ISSUER) return json({ error: "later" }, 503);
    const t = await appleTx(env, tx).catch(() => null);
    if (!t || t.bundleId !== BUNDLE || t.productId !== PRODUCT || t.revocationDate ||
        String(t.appAccountToken || "").toLowerCase() !== uid) return json({ error: "Покупка не найдена" }, 404);
    const key = "t:" + (t.originalTransactionId || tx);
    if (await this.ctx.storage.get(key)) return json({ error: "Покупка уже учтена" }, 409);
    const inv = await this.ctx.storage.get("u:" + me.by);
    me.paid = true;
    inv.paidFriends = (inv.paidFriends || 0) + 1; inv.pend = (inv.pend || 0) + 1;
    await this.ctx.storage.put({ [key]: uid, ["u:" + uid]: me, ["u:" + me.by]: inv });
    await this.fill(me.by, inv);
    return json(this.view(me));
  }

  async pool(req, b) {
    const k = req.headers.get("x-admin") || "";
    if (!this.env.REF_ADMIN || !eq(k, this.env.REF_ADMIN)) return json({ error: "no" }, 403);
    const add = (Array.isArray(b.codes) ? b.codes : []).map(String).filter((c) => /^[A-Z0-9]{6,30}$/.test(c));
    const pool = (await this.ctx.storage.get("pool")) || [];
    const have = new Set(pool);
    for (const c of add) if (!have.has(c)) { pool.push(c); have.add(c); }
    await this.ctx.storage.put("pool", pool);
    return json({ ok: true, size: pool.length });
  }
}
