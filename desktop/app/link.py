"""Связка ПК <-> ретранслятор <-> телефон. Пересылает запросы телефона в локальный пульт (core2, 127.0.0.1).

  python -X utf8 link.py qr     — новый QR для привязки телефона (одноразовый, 10 минут)
  python -X utf8 link.py show   — то же и открыть картинку QR на экране
  python -X utf8 link.py run    — работать (переподключается сама; второй экземпляр сразу выходит)
  python -X utf8 link.py list   — привязанные телефоны;  link.py del <имя|начало ключа> — отвязать

Защита: сквозное шифрование (e2e.py), телефон пускается, только если его ключ привязан через QR.
Наружу пускаются только общие команды пульта (ALLOW), личные разделы закрыты.
"""
import asyncio
import base64
import itertools
import json
import os
import re
import secrets
import socket
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import websockets
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

import e2e

HERE = Path(__file__).resolve().parent
from paths import DATA, PORT, ensure_key   # не в OneDrive: тут закрытый ключ
STATE = Path(os.environ.get("PULT_LINK_STATE") or DATA / "link_state.json")
LOCK_PORT = PORT + 1         # занятый порт = link.py уже работает
RELAY = os.environ.get("PULT_RELAY") or "wss://pult-relay.laau-site.workers.dev"
CORE = os.environ.get("PULT_CORE") or f"127.0.0.1:{PORT}"
OTP_TTL = 600
BIG_FILE = 60 * 1024 * 1024
CHUNK = 200_000          # кусок base64 в одном кадре (предел кадра ретранслятора 1 МиБ); мельче — быстрее пропускает срочное
SMALL = 32_000           # ответы меньше этого уходят вперёд больших (фото, лента)

GET_OK = {"/api/chats", "/api/feed", "/api/projects", "/api/vybor", "/api/limits", "/api/search", "/api/prefs",
          "/api/screens", "/api/screen", "/api/media", "/api/vybor/img", "/api/settings", "/api/ls", "/api/oldfile", "/api/rules", "/api/later", "/api/board", "/api/links", "/api/ideas", "/api/pc/info", "/api/pc/junk", "/api/helper", "/api/control"}
POST_OK = {"/api/read", "/api/send", "/api/new", "/api/stop", "/api/edit", "/api/vybor", "/api/prefs",
           "/api/upload", "/api/voice", "/api/view", "/api/screen/ctrl", "/api/screen/mouse",
           "/api/screen/key", "/api/screen/text", "/api/fs", "/api/power",
           "/api/rules/save", "/api/rules/pc", "/api/project/rename", "/api/project/new", "/api/project/state", "/api/rules/del", "/api/rules/chat", "/api/later", "/api/later/del", "/api/board", "/api/ideas", "/api/pc", "/api/helper", "/api/control"}


DONE_QUIET = 45          # «Готово» шлём, только если чат столько секунд не начал работать снова


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def problems(lines):
    """Отдельный файл только с проблемами (телефона и компьютера) — чтобы было что чинить."""
    try:
        f = DATA / "problems.log"
        if f.exists() and f.stat().st_size > 1_000_000:
            f.replace(DATA / "problems.old.log")
        with open(f, "a", encoding="utf-8") as out:
            for x in lines:
                out.write(time.strftime("%d.%m %H:%M:%S ") + " ".join(str(x).split())[:300] + "\n")
    except OSError as e:
        log("не записал проблему:", e)


# ---------- состояние ----------
def clean_opts(o):
    """Настройки уведомлений телефона: какие события, текст ответа, тихие часы (минуты от полуночи, сдвиг пояса)."""
    r = {k: bool(o[k]) for k in ("done", "error", "choice", "preview") if k in o}
    q = o.get("quiet")
    if isinstance(q, list) and len(q) == 2 and all(isinstance(x, int) and 0 <= x < 1440 for x in q):
        r["quiet"] = q
    tz = o.get("tz")
    if isinstance(tz, int) and -50400 <= tz <= 50400:
        r["tz"] = tz
    return r


def readable(text, limit=260):
    """Ответ Claude -> пара простых строк для экрана блокировки: без разметки, блоков кода и ссылок."""
    t = re.sub(r"```.*?(```|$)", " ", str(text or ""), flags=re.S)
    t = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", t)                 # [текст](ссылка) -> текст
    t = re.sub(r"(?m)^\s*([A-Za-z]:\\.*|#{1,6}\s*|>\s*|\|.*\|)", "", t)  # пути, заголовки, цитаты, таблицы
    t = re.sub(r"(?m)^\s*[-*]\s+", "• ", t)
    t = re.sub(r"\*\*|__|`", "", t)
    t = " ".join(t.split())
    return t if len(t) <= limit else t[:limit].rsplit(" ", 1)[0] + "…"


def push_seal(static, peer_pk, obj):
    key = HKDF(hashes.SHA256(), 32, b"", b"pult/push1").derive(
        static.exchange(X25519PublicKey.from_public_bytes(e2e.b64d(peer_pk))))
    nonce = os.urandom(12)
    return e2e.b64e(nonce + ChaCha20Poly1305(key).encrypt(nonce, json.dumps(obj, ensure_ascii=False).encode(), None))


def in_quiet(o):
    q = o.get("quiet")
    if not q:
        return False
    now = int((time.time() + o.get("tz", 0)) // 60 % 1440)
    a, b = q
    return a <= now < b if a <= b else now >= a or now < b


def load():
    try:
        return json.loads(STATE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        st = {"room": secrets.token_urlsafe(16), "pc_key": secrets.token_urlsafe(32),
              "sk": e2e.b64e(e2e.priv_bytes(e2e.new_key())), "relay": RELAY, "devices": [], "otp": None}
        save(st)
        return st


def save(st):
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(st, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, STATE)


def make_qr():
    st = load()
    otp = secrets.token_urlsafe(16)
    st["otp"] = {"v": otp, "until": time.time() + OTP_TTL}
    save(st)
    pk = e2e.b64e(e2e.pub_bytes(e2e.load_priv(e2e.b64d(st["sk"]))))
    import socket
    name = os.environ.get("COMPUTERNAME") or socket.gethostname().split(".")[0] or "ПК"
    import urllib.parse
    uri = "pult://pair?" + urllib.parse.urlencode({"v": 1, "u": st["relay"], "r": st["room"], "k": pk, "o": otp, "n": name})
    code = put_code(st["relay"], uri)
    import qrcode
    from PIL import Image, ImageDraw, ImageFont
    qr = qrcode.make(uri, box_size=8, border=2).get_image().convert("RGB")
    img = Image.new("RGB", (qr.width, qr.height + 110), "white")
    img.paste(qr, (0, 0))
    d = ImageDraw.Draw(img)
    f1 = f2 = None
    for mono, sans in (("consola.ttf", "arial.ttf"), ("Menlo.ttc", "Helvetica.ttc"),
                       ("/System/Library/Fonts/Menlo.ttc", "/System/Library/Fonts/Helvetica.ttc")):
        try:
            f1, f2 = ImageFont.truetype(mono, 44), ImageFont.truetype(sans, 20)
            break
        except OSError:
            pass
    if f1 is None:
        f1 = f2 = ImageFont.load_default(size=30)
    shown = code[:5] + "-" + code[5:] if code else "код недоступен"
    d.text((qr.width // 2, qr.height + 10), "или введи код в приложении", font=f2, fill="#555", anchor="mt")
    d.text((qr.width // 2, qr.height + 42), shown, font=f1, fill="black", anchor="mt")
    out = DATA / "pair_qr.png"
    img.save(out)
    return uri, out, shown


CODE_ABC = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"   # Crockford base32: без I, L, O, U


def code_keys(code):
    import hashlib
    return (hashlib.sha256(b"pult-code-id:" + code.encode()).hexdigest(),
            hashlib.sha256(b"pult-code-key:" + code.encode()).digest())


def put_code(relay, uri):
    """Короткий код (50 бит) -> на ретранслятор кладётся ссылка сопряжения, зашифрованная ключом из кода."""
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    base = relay.replace("wss://", "https://", 1).replace("ws://", "http://", 1).rstrip("/")
    for _ in range(3):
        code = "".join(secrets.choice(CODE_ABC) for _ in range(10))
        cid, key = code_keys(code)
        nonce = os.urandom(12)
        blob = e2e.b64e(nonce + ChaCha20Poly1305(key).encrypt(nonce, uri.encode(), None))
        req = urllib.request.Request(f"{base}/v1/code/{cid}", data=blob.encode(), method="PUT",
                                     headers={"Content-Type": "text/plain", "User-Agent": "PultLink/1"})
        try:
            urllib.request.urlopen(req, timeout=15).read()
            return code
        except urllib.error.HTTPError as e:
            if e.code != 409:
                log("код не сохранён:", e.code)
                return None
        except OSError as e:
            log("код не сохранён:", e)
            return None
    return None


# ---------- запросы к пульту ----------
def core_key():
    return ensure_key()


FWD_HEADERS = {"X-Upload-Id", "X-Offset", "X-Last", "X-Name"}     # заголовки загрузки файла, остальные не пускаем


def core_req(m, p, body=None, ctype=None, stream=False, headers=None):
    req = urllib.request.Request(f"http://{CORE}{p}", data=body, method=m)
    req.add_header("Host", CORE)
    req.add_header("X-Desk-Key", core_key())
    req.add_header("User-Agent", "PultLink iPhone")
    if ctype:
        req.add_header("Content-Type", ctype)
    for k, v in (headers or {}).items():
        if k in FWD_HEADERS:
            req.add_header(k, str(v)[:200])
    try:
        return urllib.request.urlopen(req, timeout=None if stream else 120)
    except urllib.error.HTTPError as e:
        return e


def allowed(m, p):
    path = p.split("?", 1)[0]
    return path in (GET_OK if m == "GET" else POST_OK if m == "POST" else ())


def drop_stream(r):
    """Закрыть поток событий, не останавливая связь: простой close() ждёт, пока пульт что-нибудь пришлёт (до 15 с)."""
    def go():
        try:
            r.fp.raw._sock.shutdown(socket.SHUT_RDWR)     # будит нить, которая ждёт чтения
        except (OSError, AttributeError):
            pass
        try:
            r.close()
        except Exception:
            pass

    threading.Thread(target=go, daemon=True).start()


# ---------- телефон (одна сессия на sid) ----------
class Phone:
    def __init__(self, link, sid):
        self.link, self.sid = link, sid
        self.sess = None
        self.pk = None
        self.authed = False
        self.streams = []        # открытые потоки событий (закрыть при уходе)
        self.closed = False

    async def send(self, obj):
        big = len(obj.get("raw") or obj.get("j") or "") >= SMALL
        self.link.put(self.sid, self.sess, obj, big)

    async def on_frame(self, frame):
        if self.sess is None:
            return await self.handshake(frame)
        try:
            msg = self.sess.open(frame)
        except Exception as ex:
            log(f"[{self.sid}] битый кадр — отключаю: {type(ex).__name__} nrx={self.sess.nrx} len={len(frame)} head={str(frame)[:60]!r}")
            return await self.link.kick(self.sid)
        if not self.authed:
            return await self.pair(msg)
        asyncio.create_task(self.handle(msg))

    async def handshake(self, frame):
        try:
            hi = json.loads(frame)
            assert hi.get("t") == "hi" and hi.get("v") == 1
            pk, pe, pn = e2e.b64d(hi["pk"]), e2e.b64d(hi["e"]), e2e.b64d(hi["n"])
            assert len(pk) == 32 and len(pe) == 32 and len(pn) == 16
        except Exception:
            return await self.link.kick(self.sid)
        msg, e, n = e2e.hello()
        self.link.put(self.sid, None, json.dumps(msg))
        self.sess = e2e.Session(self.link.sk, pk, e, pe, pn, n, is_pc=True)
        self.pk = hi["pk"]
        dev = self.link.device(self.pk)
        self.authed = dev is not None
        await self.send({"t": "ready", "paired": self.authed, "name": dev["name"] if dev else ""})
        log(f"[{self.sid}] подключился: {dev['name'] if dev else 'новый, ждёт привязки'}")

    async def pair(self, msg):
        st = load()
        otp = st.get("otp") or {}
        ok = (msg.get("t") == "pair" and otp.get("v") and time.time() < otp.get("until", 0)
              and secrets.compare_digest(str(msg.get("o", "")), otp["v"]))
        if not ok:
            await self.send({"t": "pair", "ok": False, "error": "Код устарел — покажи на ПК новый QR."})
            return await self.link.kick(self.sid)
        name = str(msg.get("name") or "телефон")[:60]
        st["otp"] = None
        st["devices"] = [d for d in st["devices"] if d["pk"] != self.pk] + [{"pk": self.pk, "name": name, "added": int(time.time())}]
        save(st)
        self.authed = True
        log(f"[{self.sid}] привязан новый телефон: {name}")
        await self.send({"t": "pair", "ok": True})

    async def handle(self, msg):
        rid, m, p = msg.get("id"), str(msg.get("m", "")), str(msg.get("p", ""))
        log(f"[{self.sid}] запрос {m} {p[:80]}")
        if m == "EVENTS":
            return self.events(rid, p)
        if m == "POST" and p == "/link/push":            # телефон сообщает свой токен APNs
            b = msg.get("b")
            if b is None and "raw" in msg:
                try:
                    b = json.loads(base64.b64decode(msg["raw"]))
                except ValueError:
                    b = None
            b = b if isinstance(b, dict) else {}
            tok = str(b.get("tok", ""))
            ok = 32 <= len(tok) <= 200 and all(c in "0123456789abcdef" for c in tok)
            if ok:
                st = load()
                for d in st["devices"]:
                    if d["pk"] == self.pk:
                        d["push"] = tok if b.get("on", True) else None
                        if isinstance(b.get("opts"), dict):
                            d["opts"] = clean_opts(b["opts"])
                save(st)
                log(f"[{self.sid}] push-токен {'сохранён' if b.get('on', True) else 'выключен'}")
            return await self.send({"id": rid, "s": 200 if ok else 400, "j": json.dumps({"ok": ok})})
        if m == "POST" and p == "/link/log":             # телефон отдаёт записанные у себя проблемы
            try:
                b = msg["b"] if "b" in msg else json.loads(base64.b64decode(msg.get("raw") or ""))
                lines = b["lines"][-100:]
                ok = isinstance(lines, list)
            except (ValueError, KeyError, TypeError):
                ok = False
            if ok:
                problems(f"телефон: {x}" for x in lines)
            return await self.send({"id": rid, "s": 200 if ok else 400, "j": json.dumps({"ok": ok})})
        if m == "POST" and p == "/link/unpair":          # телефон просит забыть его
            st = load()
            st["devices"] = [d for d in st["devices"] if d["pk"] != self.pk]
            save(st)
            self.authed = False
            log(f"[{self.sid}] телефон отвязался сам")
            return await self.send({"id": rid, "s": 200, "j": json.dumps({"ok": True})})
        if not allowed(m, p):
            return await self.send({"id": rid, "s": 403, "j": json.dumps({"error": "закрыто"})})
        body, ctype = None, None
        if "raw" in msg:
            body, ctype = base64.b64decode(msg["raw"]), msg.get("ct") or "application/octet-stream"
        elif "b" in msg:
            body, ctype = json.dumps(msg["b"], ensure_ascii=False).encode(), "application/json"
        h = msg.get("h") if isinstance(msg.get("h"), dict) else None
        try:
            p = urllib.parse.quote(p, safe="/?&=%+:,;@!$'()*~-._")     # кириллица в пути → %XX
            r = await asyncio.to_thread(core_req, m, p, body, ctype, False, h)
            if int(r.headers.get("Content-Length") or 0) > BIG_FILE:
                r.close()
                return await self.send({"id": rid, "s": 413, "j": json.dumps({"error": "Файл больше 60 МБ — так его не передать."}, ensure_ascii=False)})
            data, ct = await asyncio.to_thread(r.read), r.headers.get("Content-Type", "")
            status = getattr(r, "status", None) or r.code
        except Exception as e:
            log(f"[{self.sid}] {m} {p}: {e}")
            return await self.send({"id": rid, "s": 502, "j": json.dumps({"error": "Пульт на компе не ответил."}, ensure_ascii=False)})
        if ct.startswith("application/json"):
            text = data.decode("utf-8", "replace")
            if len(text) < CHUNK:
                return await self.send({"id": rid, "s": status, "j": text})
            data, ct = text.encode(), "application/json"
        raw = base64.b64encode(data).decode()
        parts = [raw[i:i + CHUNK] for i in range(0, len(raw), CHUNK)] or [""]
        for i, part in enumerate(parts):
            await self.send({"id": rid, "s": status, "ct": ct, "part": i, "of": len(parts), "raw": part})

    def events(self, rid, p):
        """Поток событий пульта (SSE) — читается в отдельной нити, каждое событие уходит кадром."""
        loop = asyncio.get_running_loop()
        w = (p.split("w=", 1)[1] if "w=" in p else "") or self.sid

        def run():
            try:
                r = core_req("GET", "/api/events?w=" + w, stream=True)
                self.streams.append(r)
                if self.closed:                    # телефон ушёл, пока поток открывался
                    return drop_stream(r)
                for line in r:
                    if line.startswith(b"data: "):
                        ev = line[6:].decode("utf-8", "replace").strip()
                        asyncio.run_coroutine_threadsafe(self.send({"id": rid, "ev": ev}), loop)
            except Exception:
                pass
            asyncio.run_coroutine_threadsafe(self.send({"id": rid, "end": True}), loop)

        threading.Thread(target=run, daemon=True).start()

    def close(self):
        self.closed = True
        for r in self.streams:
            drop_stream(r)


# ---------- связь с ретранслятором ----------
def waiting(items):
    """Сколько чатов ждут человека или с непрочитанным ответом (за 3 дня, чтобы старьё не висело цифрой вечно)."""
    if items is None:
        return None
    since = time.time() - 3 * 86400

    def need(c):
        at = c.get("last_at") or 0
        if c.get("archive") or at <= since:
            return False
        if c.get("state") == "waiting_user":
            return True
        return (c.get("state") not in ("working", "queued", "sending")
                and c.get("last_who") == "claude" and (c.get("read_at") or 0) < at)

    return sum(1 for c in items if need(c))


class Link:
    def __init__(self):
        st = load()
        self.st = st
        self.sk = e2e.load_priv(e2e.b64d(st["sk"]))
        self.ws = None
        self.phones = {}
        self.turn = {}          # sid -> сколько раз чат начинал работать
        self.outbox = asyncio.PriorityQueue()     # кадры телефонам; приём от релея не ждёт отправку
        self.order = itertools.count()

    def device(self, pk):
        return next((d for d in load()["devices"] if d["pk"] == pk), None)

    def put(self, sid, sess, obj, big=False):
        """Кадр в очередь. sess=None — obj уже готовая строка; иначе шифруется перед самой отправкой."""
        self.outbox.put_nowait((int(big), next(self.order), sid, sess, obj, time.monotonic()))

    async def kick(self, sid):
        self.put(sid, None, None)

    async def writer(self, ws):
        while True:
            _, _, sid, sess, obj, queued = await self.outbox.get()
            ph = self.phones.get(sid)
            if ph is None or (sess is not None and ph.sess is not sess):
                continue                               # телефон уже ушёл — не занимаем канал
            if obj is None:
                frame = {"t": "kick", "sid": sid}
            else:
                frame = {"sid": sid, "d": obj if sess is None else sess.seal(obj)}
            try:
                t = time.monotonic()
                await ws.send(json.dumps(frame))
            except websockets.ConnectionClosed:
                return
            took, waited = time.monotonic() - t, t - queued
            if took > 1 or waited > 1:
                log(f"[{sid}] медленная отправка: ждала {waited:.1f} с, шла {took:.1f} с")
                problems([f"комп: медленная отправка на телефон: ждала {waited:.1f} с, шла {took:.1f} с"])

    async def lag(self):
        """Пишет в журнал, если что-то остановило всю связь."""
        while True:
            t = time.monotonic()
            await asyncio.sleep(1)
            if time.monotonic() - t > 2:
                log(f"связь стояла {time.monotonic() - t - 1:.1f} с")
                problems([f"комп: связь стояла {time.monotonic() - t - 1:.1f} с"])

    # ---------- push: чат закончил работу -> уведомление на телефоны ----------
    def watch_runs(self, loop):
        """Следит за событиями пульта; working -> idle/error/waiting_user = уведомление."""
        prev = {}
        while True:
            try:
                r = core_req("GET", "/api/events?w=link-push", stream=True)
                for line in r:
                    if not line.startswith(b"data: "):
                        continue
                    try:
                        ev = json.loads(line[6:])
                    except ValueError:
                        continue
                    if ev.get("type") == "control":
                        asyncio.run_coroutine_threadsafe(self.alert(ev), loop)
                        continue
                    if ev.get("type") != "run" or not ev.get("sid"):
                        continue
                    sid, state = ev["sid"], ev.get("state") or "idle"
                    was = prev.get(sid)
                    prev[sid] = state
                    if state in ("working", "queued"):          # чат снова работает — отложенное «Готово» не нужно
                        self.turn[sid] = self.turn.get(sid, 0) + 1
                    if was not in ("working", "queued") or state not in ("idle", "error", "waiting_user"):
                        continue
                    asyncio.run_coroutine_threadsafe(self.notify(sid, state, ev.get("note") or ""), loop)
            except Exception as e:
                log("события пульта:", type(e).__name__, e)
            time.sleep(5)

    async def notify(self, sid, state, note):
        devs = [d for d in load()["devices"] if d.get("push")]
        if not devs or not self.ws:
            return
        turn = self.turn.get(sid, 0)
        await asyncio.sleep(1.5)                    # пусть индекс дочитает последний ответ
        items = await self.chat_list()
        chat = next((c for c in items or [] if c.get("last_sid") == sid), None) or {}
        badge = waiting(items)
        title = (chat.get("title") or "Чат")[:80]
        ask = {}
        try:
            ask = json.loads(chat.get("ask") or "{}")
        except ValueError:
            pass
        kind = {"idle": "done", "error": "error", "waiting_user": "choice"}[state]
        cat, plain = "CHAT", ""
        if state == "error":
            plain = "Ошибка: " + note[:160] if note else "Ошибка"
        elif ask.get("pages"):
            kind, cat = "choice", "VYBOR"
            plain = "Нужен твой выбор: " + (ask["pages"][0].get("title") or "страница выбора")
        elif ask.get("list"):
            kind = "choice"
            q = ask["list"][0]
            plain = (q.get("q") or "Нужен твой выбор") + " — " + " / ".join(q.get("options", [])[:4])
        elif chat.get("last_who") == "claude" and chat.get("last_text"):
            plain = chat["last_text"].split("```")[0].strip()
        if kind == "done":
            if (chat.get("last_text") or "").strip().lower().strip(".!") in ("ок", "ok"):   # служебный ответ при переезде
                return
            await asyncio.sleep(DONE_QUIET)         # Claude часто сам продолжает после паузы: ждём, что ответ правда закончен
            if self.turn.get(sid, 0) != turn:
                return
        template = {"done": "Готово — ответ ждёт тебя", "error": "Ошибка", "choice": "Ждёт твоего решения"}[kind]
        sub = {"done": "Готово", "error": "Ошибка", "choice": "Ждёт решения"}[kind]
        for d in devs:
            o = d.get("opts") or {}
            if o.get(kind) is False:
                continue
            # открытым текстом через релей и Apple идёт только «Готово»; название и ответ — шифром для этого телефона
            enc = self.sealed(d, title, sub, plain if o.get("preview", True) else "")   # название чата видно всегда
            await self.push([d["push"]], "Пульт", template, chat.get("id", ""), cat, in_quiet(o), badge, enc)

    async def chat_list(self):
        try:
            r = await asyncio.to_thread(core_req, "GET", "/api/chats")
            return json.loads(await asyncio.to_thread(r.read)).get("items") or []
        except Exception:
            return None

    def sealed(self, dev, title, sub, text):
        """Название и текст уведомления, прочитать которые может только этот телефон (ios/Shared/PushBox.swift)."""
        return push_seal(self.sk, dev["pk"], {"t": title[:80], "s": sub, "b": readable(text)})

    async def push(self, toks, title, body, chat, cat, quiet, badge, enc=""):
        o = {"t": "push", "tok": toks, "title": title, "body": body[:200], "chat": chat, "cat": cat, "quiet": quiet}
        if enc:
            o["enc"] = enc
        if badge is not None:                       # цифра на значке приложения
            o["badge"] = badge
        await self.ws.send(json.dumps(o, ensure_ascii=False))

    async def alert(self, ev):
        """Уведомление от «Контроля»: напоминание, зависший чат, лимит, компьютер, сводка."""
        devs = [d for d in load()["devices"] if d.get("push")]
        if not devs or not self.ws:
            return
        badge = waiting(await self.chat_list())
        for d in devs:
            o = d.get("opts") or {}
            text = str(ev.get("text") or "") if o.get("preview", True) else ""
            enc = self.sealed(d, str(ev.get("title") or "Контроль"), "", text)
            await self.push([d["push"]], "Пульт", "Открой «Контроль» в Пульте", str(ev.get("chat") or ""), "CHAT", in_quiet(o), badge, enc)

    def push_result(self, o):
        if o.get("gone"):
            st = load()
            for d in st["devices"]:
                if d.get("push") in o["gone"]:
                    d["push"] = None
            save(st)
            log("push: убраны устаревшие токены", len(o["gone"]))
        if o.get("err"):
            log("push: ошибка", o["err"])

    async def run(self):
        threading.Thread(target=self.watch_runs, args=(asyncio.get_running_loop(),), daemon=True).start()
        url = f"{self.st['relay']}/v1/pc/{self.st['room']}"
        delay = 1
        lag = asyncio.create_task(self.lag())
        while True:
            writer = None
            try:
                async with websockets.connect(url, additional_headers={"X-Pc-Key": self.st["pc_key"]},
                                              max_size=2 ** 21, ping_interval=25) as ws:
                    self.ws, delay = ws, 1
                    log("на связи с ретранслятором")
                    self.outbox = asyncio.PriorityQueue()
                    writer = asyncio.create_task(self.writer(ws))
                    async for raw in ws:
                        await self.on_relay(json.loads(raw))
            except Exception as e:
                log(f"связь оборвалась: {type(e).__name__}: {e}")
            finally:
                self.ws = None
                if writer:
                    writer.cancel()
                for ph in self.phones.values():
                    ph.close()
                self.phones.clear()
            await asyncio.sleep(delay)
            delay = min(delay * 2, 60)

    async def on_relay(self, o):
        t, sid = o.get("t"), o.get("sid")
        if t == "hello":
            for s in o.get("phones", []):
                self.phones[s] = Phone(self, s)
        elif t == "open":
            self.phones[sid] = Phone(self, sid)
        elif t == "close":
            ph = self.phones.pop(sid, None)
            if ph:
                ph.close()
        elif t == "pushr":
            self.push_result(o)
        elif t == "full":
            log("ретранслятор: места для телефона кончились, закрыл самое старое соединение")
            problems(["комп: места для телефона на ретрансляторе кончились, закрыто самое старое соединение"])
        elif t == "m" and sid in self.phones:
            await self.phones[sid].on_frame(o["d"])


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "run"
    if cmd in ("qr", "show"):
        uri, out, code = make_qr()
        print(uri)
        print("код:", code)
        print(out)
        if cmd == "show":
            os.startfile(out)
    elif cmd == "list":
        for d in load()["devices"]:
            print(d["name"], d["pk"][:10], time.strftime("%d.%m.%Y", time.localtime(d["added"])))
    elif cmd == "del":
        st = load()
        st["devices"] = [d for d in st["devices"] if sys.argv[2] not in (d["name"], d["pk"][:len(sys.argv[2])])]
        save(st)
    else:
        import socket
        lock = socket.socket()
        try:
            lock.bind(("127.0.0.1", LOCK_PORT))
        except OSError:
            return                                   # уже работает
        if sys.stdout is None:                       # pythonw: пишем в файл
            lf = DATA / "link.log"
            if lf.exists() and lf.stat().st_size > 1_000_000:
                lf.unlink()
            sys.stdout = sys.stderr = open(lf, "a", encoding="utf-8", buffering=1)
        asyncio.run(Link().run())


if __name__ == "__main__":
    main()
