"""Новое ядро пульта: список и лента из своей базы, отправка через отдельный процесс runner.py.

Запуск: python core2\\server.py   (слушает только 127.0.0.1:8890; другие устройства — через tailscale serve, порт 8443)
Старый пульт (порт 8787) не трогает; журналы и desk_meta.json только читает.
"""
import access
import gzip
import hashlib
import io
import json
import queue
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import actions
import rules
import auth
import bridge
import db
import board
import extra
import ideas
import swr
import system
import indexer
import notify
import pair
import screen
import files
import pcctl
import work
import control

from paths import DATA, PORT
WEB = Path(__file__).resolve().parent / "web"
STATIC = {"/": ("index.html", "text/html; charset=utf-8"), "/app.js": ("app.js", "text/javascript; charset=utf-8"),
          "/app.css": ("app.css", "text/css; charset=utf-8"),
          "/screen.js": ("screen.js", "text/javascript; charset=utf-8"),
          "/ui.js": ("ui.js", "text/javascript; charset=utf-8"),
          "/icon.png": ("icon.png", "image/png"),
          **{f"/{n}.js": (f"{n}.js", "text/javascript; charset=utf-8") for n in ("chatx", "pages", "work", "know", "video", "mybets", "themes")},
          "/extra.css": ("extra.css", "text/css; charset=utf-8"),
          **{f"/bg/{p.name}": (f"bg/{p.name}", "image/jpeg") for p in (WEB / "bg").glob("*.jpg")},
          "/app.webmanifest": ("app.webmanifest", "application/manifest+json")}
# Строже старого: без встроенных скриптов и стилей, без чужих адресов.
CSP = ("default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self'; "
       "media-src blob:; frame-src 'self'; "
       "manifest-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
# Ставочник — чужая для окна страница: в песочнице без своего адреса (ключ окна ей не виден) и без связи наружу.
PAGE_MAX = 200
BODY_MAX = 512 * 1024

LOG = DATA / "core.log"
_local = threading.local()


def log(msg):
    try:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%d.%m.%Y %H:%M:%S')}  {msg}\n")
    except OSError:
        pass


def con():
    if not hasattr(_local, "con"):
        _local.con = db.connect()
        _local.con.execute("PRAGMA query_only=ON")
    return _local.con


def chats(q):
    try:
        have = int(q.get("rev", -1))
    except ValueError:
        have = -1
    st = dict(indexer.state)
    if have == st["rev"]:
        return {"same": True, "state": st}
    rows = con().execute(indexer.LIST_SQL + " ORDER BY last_at DESC").fetchall()
    return {"state": st, "items": [dict(r) for r in rows]}


def feed(q):
    chat = q.get("chat", "")
    if not indexer.CHAT_ID.fullmatch(chat):
        raise ValueError("нет такого чата")
    try:
        n = max(1, min(int(q.get("n", 80)), PAGE_MAX))
        before = [int(x) for x in q["before"].split(".")] if q.get("before") else None
        after = [int(x) for x in q["after"].split(".")] if q.get("after") else None
    except ValueError:
        raise ValueError("плохой запрос")
    if any(x is not None and len(x) != 2 for x in (before, after)):
        raise ValueError("плохой запрос")
    c = con()
    head = c.execute("SELECT id, title, project, pin, archive, sessions, msgs, last_at, ctx, state, note FROM chats WHERE id=?", (chat,)).fetchone()
    if not head:
        raise ValueError("нет такого чата")
    # Порядок по времени: после переезда чата в старую сессию ещё могут дописать, и по номеру сессии
    # такие сообщения встали бы выше новых. t не убывает внутри сессии, чтобы её строки не менялись местами.
    sql = ("SELECT * FROM (SELECT m.id, s.seq, m.key, m.who, m.text, m.at, m.mid, m.n, "
           "CAST(max(m.at) OVER (PARTITION BY m.sid ORDER BY m.id) * 1000 AS INTEGER) AS t "
           "FROM messages m JOIN sessions s ON s.sid=m.sid WHERE s.chat_id=?)")
    args = [chat]
    if before:
        sql += " WHERE (t, id) < (?, ?)"
        args += before
    if after:           # дочитка: всё начиная с последней известной строки (блок действий мог дорасти)
        rows = c.execute(sql + " WHERE (t, id) >= (?, ?) ORDER BY t, id LIMIT ?", args + after + [PAGE_MAX * 5]).fetchall()
        older = None
    else:
        rows = c.execute(sql + " ORDER BY t DESC, id DESC LIMIT ?", args + [n + 1]).fetchall()
        older = len(rows) > n
        rows = rows[:n][::-1]
    items = []
    for r in rows:
        x = {"k": f"{r['t']}.{r['id']}", "who": r["who"], "at": r["at"], "seq": r["seq"]}
        if r["who"] == "tool":
            x.update(items=json.loads(r["text"]), count=r["n"])
        else:
            x["text"] = r["text"]
            if r["mid"]:
                x["mid"] = True
        items.append(x)
    last = c.execute("SELECT last_sid FROM chats WHERE id=?", (chat,)).fetchone()["last_sid"]
    return {"chat": {**dict(head), "last_sid": last, "prefs": actions.prefs_of(last)}, "items": items, "older": older, "rev": indexer.state["rev"]}


def mark_read(d):
    chat, at = str(d.get("chat") or ""), d.get("at")
    if not indexer.CHAT_ID.fullmatch(chat) or not isinstance(at, (int, float)) or not 0 < at < time.time() + 86400:
        raise ValueError("плохой запрос")
    indexer.submit(("read", chat, float(at)))
    notify.clear(chat)
    return {"ok": True}


GET = {"/api/chats": chats, "/api/feed": feed,
       "/api/projects": lambda q: actions.projects(con(), q), "/api/vybor": lambda q: actions.vybor_get(con(), q),
       "/api/screens": screen.screens, "/api/settings": notify.settings, "/api/devices": pair.devices,
       "/api/prefs": lambda q: actions.prefs_get(con(), q), "/api/rules": rules.list_rules, "/api/search": lambda q: actions.search(con(), q),
       "/api/limits": extra.limits, "/api/board": board.get, "/api/links": actions.links_get, "/api/ideas": ideas.get, "/api/later": work.later_get, "/api/ls": pcctl.ls,
       "/api/pc/info": system.info, "/api/pc/junk": system.junk, "/api/control": control.get, "/api/helper": lambda q: actions.helper_get(con(), q)}
POST = {"/api/read": mark_read,
        "/api/send": lambda d: actions.send(con(), d), "/api/new": lambda d: actions.new_chat(con(), d),
        "/api/stop": lambda d: actions.stop(con(), d), "/api/prefs": lambda d: actions.prefs_set(con(), d),
        "/api/edit": lambda d: actions.edit(con(), d), "/api/roll": lambda d: actions.roll(con(), d),
        "/api/open": lambda d: actions.open_folder(con(), d),
        "/api/rules/pc": rules.save_pc, "/api/project/rename": lambda d: actions.project_rename(con(), d),
        "/api/project/new": lambda d: actions.project_new(con(), d), "/api/project/state": lambda d: actions.project_state(con(), d), "/api/rules/save": rules.save_rule, "/api/rules/del": rules.del_rule, "/api/rules/chat": rules.chat_rules,
        "/api/vybor": lambda d: actions.vybor_save(con(), d),
        "/api/view": notify.view, "/api/settings": notify.save_settings,
        "/api/screen/ctrl": screen.set_ctrl, "/api/screen/mouse": screen.mouse,
        "/api/screen/key": screen.key, "/api/screen/text": screen.text,
        "/api/devices/del": pair.delete,
        "/api/board": board.save, "/api/ideas": ideas.save,
        "/api/fs": pcctl.act, "/api/power": pcctl.power, "/api/pc": system.act,
        "/api/later": work.later_add, "/api/later/del": work.later_del,
        "/api/control": control.post,
        "/api/helper": lambda d: actions.helper_send(con(), d)}
PAIR = {}                   # вход по коду из Telegram был только в личном пульте


def gate(path, fn):
    """Для запросов с телефона: опасное — только после «Разрешить» в окне на компьютере."""
    kinds = {"/api/rules/pc": ("rules", "Телефон хочет изменить файл правил Claude на этом компьютере."),
             "/api/power": ("power", "Телефон хочет заблокировать, усыпить или выключить компьютер."),
             "/api/screen/ctrl": ("screen", "Телефон хочет управлять мышью и клавиатурой этого компьютера."),
             "/api/fs": ("fs", "Телефон хочет открыть или удалить файл на этом компьютере."),
             "/api/pc": ("pc", "Телефон хочет читать или менять буфер обмена, закрывать программы и убирать файлы в Корзину.")}
    if path not in kinds:
        return fn
    kind, text = kinds[path]

    def run(d):
        if path == "/api/fs" and d.get("a") not in ("open", "trash"):
            return fn(d)
        if path == "/api/screen/ctrl" and d.get("on") is not True:
            return fn(d)
        if path == "/api/pc" and d.get("a") == "scan":      # поиск ничего не меняет
            return fn(d)
        if not access.confirm(kind, text):
            if kind == "screen":
                raise ValueError("Компьютер ждёт «Разрешить» в своём окне. Чтобы не спрашивал, включи в программе «Пульт» на компьютере «Управлять с телефона без вопроса».")
            raise ValueError("Не разрешено на компьютере.")
        return fn(d)
    return run


BIG = {"/api/helper", "/api/rules/save", "/api/rules/pc", "/api/send", "/api/new", "/api/vybor", "/api/screen/text", "/api/pc", "/api/control"}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60
    server_version = "core2"
    sys_version = ""
    _static = {}

    def log_message(self, *a):
        pass

    def reply(self, code, body, ctype="application/json; charset=utf-8", cache="no-store", etag=None, keep=True, extra=()):
        if len(body) > 1024 and not ctype.startswith("image/") and "gzip" in (self.headers.get("Accept-Encoding") or "").lower():
            body, zipped = gzip.compress(body, 5), True
        else:
            zipped = False
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache)
        self.send_header("Vary", "Accept-Encoding")
        if zipped:
            self.send_header("Content-Encoding", "gzip")
        if etag:
            self.send_header("ETag", etag)
        for name, value in extra:
            self.send_header(name, value)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        if ctype.startswith("text/html"):
            self.send_header("Content-Security-Policy", CSP)
        if not keep:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def js(self, data, code=200, keep=True):
        self.reply(code, json.dumps(data, ensure_ascii=False).encode("utf-8"), keep=keep)

    def static(self, name, ctype):
        f = WEB / name
        st = f.stat()
        c = Handler._static.get(name)
        if not c or c[0] != (st.st_size, st.st_mtime_ns):
            body = f.read_bytes()
            c = Handler._static[name] = ((st.st_size, st.st_mtime_ns), body, '"' + hashlib.sha256(body).hexdigest()[:24] + '"')
        if c[2] in (self.headers.get("If-None-Match") or ""):
            self.send_response(304)
            self.send_header("ETag", c[2])
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        # фото фонов не меняются — окно держит их у себя и не перепрашивает
        self.reply(200, c[1], ctype, cache="max-age=2592000" if name.startswith("bg/") else "no-cache", etag=c[2])

    def do_GET(self):
        if not auth.host_ok(self.headers.get("Host"), PORT):
            return self.js({"error": "чужой адрес"}, 421, keep=False)
        u = urllib.parse.urlsplit(self.path)
        if u.path in STATIC:
            return self.static(*STATIC[u.path])
        if not u.path.startswith("/api/"):
            return self.js({"error": "нет такой страницы"}, 404)
        if not auth.authed(self.headers):
            return self.js({"error": "нет доступа"}, 403)
        if u.path == "/api/events":
            return self.events(dict(urllib.parse.parse_qsl(u.query)).get("w", ""))
        if u.path == "/api/screen":
            try:
                body = screen.jpeg(dict(urllib.parse.parse_qsl(u.query)))
            except ValueError as e:
                return self.js({"error": str(e)}, 400)
            except Exception as e:
                log(f"экран: {type(e).__name__}: {e}")
                return self.js({"error": "не получилось снять экран"}, 500)
            st = screen.state()
            try:
                return self.reply(200, body, "image/jpeg", extra=(("X-Ctrl", str(st["left"] if st["on"] else 0)),))
            except ConnectionError:
                self.close_connection = True
                return
        if u.path in ("/api/media", "/api/oldfile"):
            return self.file(u.path, dict(urllib.parse.parse_qsl(u.query)))
        if u.path == "/api/vybor/img":
            try:
                body, ctype = actions.vybor_image(dict(urllib.parse.parse_qsl(u.query)))
            except ValueError as e:
                return self.js({"error": str(e)}, 404)
            return self.reply(200, body, ctype)
        fn = GET.get(u.path)
        if not fn:
            return self.js({"error": "нет такой команды"}, 404)
        try:
            self.js(fn(dict(urllib.parse.parse_qsl(u.query))))
        except (ValueError, KeyError, TypeError) as e:
            self.js({"error": str(e) or "плохой запрос"}, 400)
        except ConnectionError:
            self.close_connection = True
        except Exception as e:
            log(f"{u.path}: {type(e).__name__}: {e}")
            self.js({"error": "не получилось"}, 500)

    def events(self, wid):
        """Один поток событий на окно (SSE). Ключ идёт заголовком, как у остальных запросов."""
        q = indexer.subscribe()
        notify.opened(wid)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Connection", "close")
            self.close_connection = True
            self.end_headers()
            ev = {"type": "hello", "rev": indexer.state["rev"], "state": dict(indexer.state), "run": bridge.snapshot()}
            while True:
                self.wfile.write(b"data: " + json.dumps(ev, ensure_ascii=False).encode("utf-8") + b"\n\n" if ev else b": \n\n")
                self.wfile.flush()
                try:
                    ev = q.get(timeout=15)
                except queue.Empty:
                    ev = None           # пустая строка раз в 15 с — чтобы связь не считалась мёртвой
                if q not in indexer.subs:
                    break
        except (ConnectionError, OSError):
            pass
        finally:
            indexer.unsubscribe(q)
            notify.closed(wid)

    def file(self, path, q):
        """Большие файлы кусками: фото и видео из переписки, скачивание файла с компа."""
        try:
            if path == "/api/media":
                f, ctype, size = extra.media(con(), q)
                if q.get("s") and ctype.startswith("image/"):       # телефону хватит лёгкой копии
                    body, ctype = actions._small(str(f), f.stat().st_mtime_ns, ctype)
                    src, size = io.BytesIO(body), len(body)
                else:
                    src = open(f, "rb")
            else:
                f = files.dl_path(q.get("p", ""))       # только разрешённые папки, без ключей и паролей
                ctype, size = "application/octet-stream", f.stat().st_size
                src = open(f, "rb")
        except (ValueError, OSError) as e:
            return self.js({"error": str(e) or "файл не открылся"}, 404)
        with src:
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            if size >= 0:
                self.send_header("Content-Length", str(size))
            else:
                self.close_connection = True
                self.send_header("Connection", "close")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            try:
                while chunk := src.read(2**20):
                    self.wfile.write(chunk)
            except (ConnectionError, OSError):
                self.close_connection = True

    def upload(self, n):
        """Файл идёт кусками сырыми байтами; свой заголовок X-Upload-Id не даст отправить это чужой странице."""
        try:
            args = actions.upload_check(self.headers, n)
            res = actions.upload(self.rfile, n, *args)
        except ValueError as e:
            return self.js({"error": str(e)}, 400, keep=False)
        except OSError as e:
            log(f"upload: {type(e).__name__}: {e}")
            return self.js({"error": "не получилось сохранить файл"}, 500, keep=False)
        self.js(res)

    def do_POST(self):
        if not auth.host_ok(self.headers.get("Host"), PORT):
            return self.js({"error": "чужой адрес"}, 421, keep=False)
        path = urllib.parse.urlsplit(self.path).path
        try:
            n = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self.js({"error": "нет длины"}, 411, keep=False)
        if path in PAIR:            # единственное без ключа: вход по коду из Telegram
            if not 0 <= n <= 4096:
                return self.js({"error": "слишком большой запрос"}, 413, keep=False)
            if not (self.headers.get("Content-Type") or "").startswith("application/json"):
                return self.js({"error": "плохой запрос"}, 415, keep=False)
            return self.run_cmd(path, PAIR[path], n)
        if not auth.authed(self.headers):
            return self.js({"error": "нет доступа"}, 403, keep=False)
        if path == "/api/upload":
            return self.upload(n)
        if path == "/api/voice":
            try:
                return self.js(extra.voice(self.rfile, n, self.headers.get("Content-Type") or ""))
            except (ValueError, OSError) as e:
                return self.js({"error": str(e) or "не получилось"}, 400, keep=False)
        if not 0 <= n <= (BODY_MAX if path in BIG else 4096):
            return self.js({"error": "слишком большой запрос"}, 413, keep=False)
        if not (self.headers.get("Content-Type") or "").startswith("application/json"):
            return self.js({"error": "плохой запрос"}, 415, keep=False)
        fn = POST.get(path)
        if not fn:
            return self.js({"error": "нет такой команды"}, 404, keep=False)
        if (self.headers.get("User-Agent") or "").startswith("PultLink"):
            fn = gate(path, fn)
        self.run_cmd(path, fn, n)

    def run_cmd(self, path, fn, n):
        try:
            data = json.loads(self.rfile.read(n) or b"{}")
            if not isinstance(data, dict):
                raise ValueError
            data.pop("_device", None)           # имя устройства ставит только сервер
            if path in ("/api/send", "/api/new"):
                data["_device"] = auth.who(self.headers)
            self.js(fn(data))
        except (ValueError, KeyError, TypeError) as e:
            self.js({"error": str(e) or "плохой запрос"}, 400)
        except Exception as e:
            log(f"{path}: {type(e).__name__}: {e}")
            self.js({"error": "не получилось"}, 500)


def main():
    try:
        srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError:
        sys.exit(f"Порт {PORT} занят — ядро уже запущено?")
    srv.daemon_threads = True
    access.log = notify.log = screen.log = pair.log = extra.log = swr.log = work.log = control.log = log
    indexer.start()
    screen.start()
    bridge.start()
    work.start(lambda chat, text: actions.send(con(), {"chat": chat, "text": text}))
    control.start(lambda: [dict(r) for r in con().execute(indexer.LIST_SQL)])
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
