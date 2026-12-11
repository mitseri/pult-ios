"""Действия окна: отправка, остановка, новый чат, модель, вложения, страницы выбора.

Процессами Claude управляет runner.py (через bridge); здесь — только проверки и поиск папки чата.
"""
import io
import functools
import datetime as dt
import json
import os
import re
import shutil
import threading
import time
import uuid
from pathlib import Path

import auth
import bridge
import helpdoc
import indexer
import prefs
import rules

TEXT_MAX = 100_000
from paths import DATA, PROJECTS as APPS
INBOX = APPS / "С телефона"           # документы и видео, присланные с телефона
# Фото из чата — только на время: скрытая временная папка вне рабочего стола и OneDrive, через сутки удаляются.
PHOTOS = DATA / "inbox"
PHOTO_EXT = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp", ".heic"}
PHOTO_TTL = 24 * 3600
CHUNK_MAX = 8 * 2**20
KEEP_FREE = 2 * 2**30
VYBOR = auth.ROOT / "vybor"
OLD_VYBOR = Path.home() / ".claude" / "remote-control" / "vybor"   # страницы из прежнего пульта на этом ПК
HELPER_FILE = DATA / "helper.json"
_helper_lock = threading.Lock()
VYBOR_ID = re.compile(r"^[\w\-]{1,60}$")
IMAGES = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".gif": "image/gif"}
IMAGE_MAX = 15 * 2**20


def encoded(cwd):
    """Как Claude Code называет папку журналов по рабочей папке."""
    return re.sub(r"[^A-Za-z0-9]", "-", cwd)


def resume_cwd(path, first):
    """Claude ищет сессию по папке запуска, а первая запись журнала могла прийти из другой (например, из VS Code)."""
    name = Path(path).parent.name.lower()
    if first and encoded(first).lower() == name:
        return first
    try:
        with open(path, "rb") as f:
            seen = set()
            for raw in f:
                m = re.search(rb'"cwd":("(?:[^"\\]|\\.)*")', raw)
                if m and m.group(1) not in seen:
                    seen.add(m.group(1))
                    cwd = json.loads(m.group(1))
                    if encoded(cwd).lower() == name:
                        return cwd
    except (OSError, ValueError):
        pass
    return first


def chat_row(con, chat):
    if not indexer.CHAT_ID.fullmatch(chat):
        raise ValueError("нет такого чата")
    return con.execute("SELECT c.last_sid, c.project, c.title, s.cwd, s.path FROM chats c JOIN sessions s ON s.sid=c.last_sid WHERE c.id=?", (chat,)).fetchone()


def prefs_of(sid):
    return prefs.of(prefs.read_own(), sid, auth.load_meta())


def prefs_get(con, q):
    chat = str(q.get("chat") or "")
    r = chat_row(con, chat) if chat else None
    own = prefs.read_own()
    return {"defaults": prefs.defaults(own), "prefs": prefs_of(r["last_sid"]) if r else prefs_of(chat) if chat else prefs.defaults(own)}


def prefs_set(con, d):
    sid = _sid_of(con, d) if d.get("chat") else ""
    res = bridge.call("prefs", sid=sid, prefs=prefs.clean(d.get("prefs")))
    if res.get("error"):
        raise ValueError(res["error"])
    return prefs_get(con, d)


def edit(con, d):
    chat = str(d.get("chat") or "")
    if not chat_row(con, chat):
        raise ValueError("нет такого чата")
    res = bridge.call("edit", chat=chat, fields={k: d[k] for k in ("name", "project", "pin", "archive") if k in d})
    if res.get("error"):
        raise ValueError(res["error"])
    indexer.nudge()
    return res


def project_rename(con, d):
    """Переименовать проект: всем его чатам ставится новое имя проекта."""
    old, new = str(d.get("from") or ""), re.sub(r"\s+", " ", str(d.get("to") or "")).strip()[:60]
    if not new or not old.strip():
        raise ValueError("Название не может быть пустым.")
    ids = [r["id"] for r in con.execute("SELECT id FROM chats WHERE project=? AND trash=0", (old,))]
    for cid in ids:
        res = bridge.call("edit", chat=cid, fields={"project": new})
        if res.get("error"):
            raise ValueError(res["error"])
    indexer.nudge()
    return {"ok": True, "n": len(ids)}


def project_new(con, d):
    return {"cwd": make_project(d.get("name")), "ok": True}


def project_state(con, d):
    """Проект целиком: в архив, вернуть из архива или удалить вместе с чатами.
    «Удалить» прячет чаты из пульта (их id в trash.json), журналы Claude на диске остаются."""
    name, act = str(d.get("name") or ""), d.get("a")
    if not name.strip() or act not in ("archive", "restore", "delete"):
        raise ValueError("плохой запрос")
    ids = [r["id"] for r in con.execute("SELECT id FROM chats WHERE project=? AND trash=0", (name,))]
    if act == "delete":
        indexer.hide(ids)
    else:
        for cid in ids:
            res = bridge.call("edit", chat=cid, fields={"archive": act == "archive"})
            if res.get("error"):
                raise ValueError(res["error"])
    indexer.nudge()
    return {"ok": True, "n": len(ids)}


def roll(con, d):
    r = chat_row(con, str(d.get("chat") or ""))
    if not r:
        raise ValueError("нет такого чата")
    res = bridge.call("roll", sid=r["last_sid"], cwd=resume_cwd(r["path"], r["cwd"]), project=r["project"] or "",
                      takeover=d.get("takeover") is True)
    if res.get("error"):
        raise ValueError(res["error"])
    return res


def open_folder(con, d):
    """Папка чата в Проводнике на компе. Путь берётся только из базы."""
    r = chat_row(con, str(d.get("chat") or ""))
    cwd = resume_cwd(r["path"], r["cwd"]) if r else ""
    if not cwd or not Path(cwd).is_dir():
        raise ValueError("Папка этого чата пропала.")
    os.startfile(cwd)
    return {"ok": True}


def search(con, q):
    """Поиск по тексту сообщений всех чатов: по одному самому свежему совпадению на чат."""
    needle = str(q.get("q") or "").strip().lower()[:200]
    if len(needle) < 3:
        return {"items": []}
    con.create_function("low", 1, lambda s: (s or "").lower(), deterministic=True)
    rows = con.execute("SELECT c.id, m.text, m.at, m.who FROM messages m JOIN sessions s ON s.sid=m.sid JOIN chats c ON c.id=s.chat_id "
                       "WHERE m.who<>'tool' AND c.trash=0 AND c.service=0 AND instr(low(m.text), ?)>0 ORDER BY m.at DESC LIMIT 600", (needle,))
    out = {}
    for r in rows:
        if r["id"] in out:
            continue
        text = re.sub(r"\s+", " ", r["text"])
        i = max(0, text.lower().find(needle) - 40)
        out[r["id"]] = {"id": r["id"], "at": r["at"], "text": ("…" if i else "") + text[i:i + 150]}
        if len(out) >= 30:
            break
    return {"items": list(out.values())}


def projects(con, _=None):
    home = str(Path.home())
    out = {home.lower(): (home, "Домашняя папка")}
    rows = con.execute("SELECT cwd, max(last_at) t FROM sessions WHERE cwd<>'' AND msgs>0 GROUP BY cwd ORDER BY t DESC LIMIT 200").fetchall()
    try:
        apps = [e.path for e in os.scandir(APPS) if e.is_dir()]
    except OSError:
        apps = []
    for cwd in [r["cwd"] for r in rows] + sorted(apps):
        low = cwd.lower().rstrip("\\")
        if low not in out and "\\temp\\" not in low and not low.endswith(("\\temp", "\\.claude")) and Path(cwd).is_dir():
            out[low] = (cwd, "Пульт" if low == str(auth.ROOT).lower() else Path(cwd).name or cwd)
    used = {}                   # в какой папке работали чаты каждого проекта, свежие первыми
    for r in con.execute("SELECT c.project p, s.cwd w, max(s.last_at) t FROM sessions s JOIN chats c ON c.id=s.chat_id "
                         "WHERE c.project<>'' AND s.cwd<>'' GROUP BY c.project, s.cwd ORDER BY t DESC"):
        used.setdefault(r["w"].lower().rstrip("\\"), []).append([r["p"], r["t"]])
    return {"items": [{"cwd": c, "name": n, "projects": used.get(low, [])} for low, (c, n) in out.items()], "create": True}


def make_project(name):
    """Новый проект — новая папка в «Документы/Claude». Имя без путей и служебных знаков; есть такая — берём её."""
    name = re.sub(r"\s+", " ", str(name or "")).strip(" .")
    if not name or len(name) > 60 or re.search(r'[<>:"/\\|?*\x00-\x1f]', name):
        raise ValueError("Название проекта: до 60 знаков, без / \\ : * ? \" < > |")
    if re.fullmatch(r"(?i)(con|prn|aux|nul|com\d|lpt\d)(\..*)?", name):
        raise ValueError("Windows не даёт так назвать папку, выбери другое имя.")
    APPS.mkdir(parents=True, exist_ok=True)
    folder = APPS / name
    try:
        folder.mkdir(exist_ok=True)
    except OSError:
        raise ValueError("Не получилось создать папку проекта.")
    return str(folder)


def folder_for(con, project, text):
    """Папка для нового чата, когда её не выбирали: где уже работали чаты проекта, а без проекта — по названию в тексте."""
    items = projects(con)["items"]
    if project:
        used = [(t or 0, i["cwd"]) for i in items for p, t in i["projects"] if p == project]
        if used:
            return max(used)[1]
        same = next((i["cwd"] for i in items if i["name"].lower() == project.lower()), "")
        if same:
            return same
        try:
            return make_project(project)
        except ValueError:
            return str(Path.home())
    low = " ".join((text or "").lower().replace("_", " ").split())
    best = ("", "")
    for i in items:
        if i["cwd"] == str(Path.home()):
            continue
        for n in [i["name"], *(p for p, _ in i["projects"])]:
            key = n.lower().replace("_", " ").strip()
            if len(key) >= 4 and len(key) > len(best[0]) and re.search(r"(?<!\w)" + re.escape(key) + r"(?!\w)", low):
                best = (key, i["cwd"])
    return best[1] or str(Path.home())


def _text(d):
    text = str(d.get("text") or "").strip()
    if not text:
        raise ValueError("Пустое сообщение.")
    if len(text) > TEXT_MAX:
        raise ValueError("Слишком длинное сообщение — положи текст файлом.")
    return text


def _marked(text, d):
    """Невидимая в ленте пометка для Claude: с какого устройства отправлено сообщение."""
    name = re.sub(r"[<>\[\]\x00-\x1f]+", " ", str(d.get("_device") or "")).strip()[:60]
    if not name:
        return text
    return (f"{text}\n\n{rules.OPEN_TAG}\n[Пульт] Это сообщение отправлено с устройства «{name}». "
            f"Чаты работают на компе mitseri.\n{rules.CLOSE_TAG}")


def send(con, d):
    text, cid = _text(d), str(d.get("cid") or "")[:40]
    chat = str(d.get("chat") or "")
    r = chat_row(con, chat)
    if r:
        sid, project = r["last_sid"], r["project"] or ""
        cwd = resume_cwd(r["path"], r["cwd"])
    else:                       # только что созданный чат, журнала ещё нет — папку знает runner
        sid, project, cwd = chat, "", ""
    res = bridge.call("send", sid=sid, cwd=cwd, text=_marked(text, d), cid=cid, project=project, takeover=d.get("takeover") is True)
    if res.get("error"):
        raise ValueError(res["error"])
    return {**res, "chat": chat}


def new_chat(con, d):
    text, cid, cwd = _text(d), str(d.get("cid") or "")[:40], str(d.get("cwd") or "")
    if d.get("newname"):        # «+ Новый проект»: папка создаётся только вместе с первым сообщением
        cwd = make_project(d["newname"])
        item = {"cwd": cwd, "name": Path(cwd).name}
        d = {**d, "project": ""}
    else:
        auto = not cwd          # телефон не выбирал папку — определяем сами
        if auto:
            cwd = folder_for(con, str(d.get("project") or "")[:60], text)
        item = next((p for p in projects(con)["items"] if p["cwd"] == cwd), None)
        if not item and auto:   # только что созданная пустая папка
            item = {"cwd": cwd, "name": Path(cwd).name}
    if not item:
        raise ValueError("Выбери папку проекта из списка.")
    chat = str(d.get("chat") or "")             # id придумывает окно: повтор отправки не создаст второй чат
    if not indexer.CHAT_ID.fullmatch(chat) or chat_row(con, chat) or chat in indexer.journal_files():
        chat = str(uuid.uuid4())
    want = str(d.get("project") or "")[:60]
    known = want and (not d.get("cwd") or con.execute("SELECT 1 FROM chats WHERE project=? LIMIT 1", (want,)).fetchone())
    res = bridge.call("send", sid=chat, cwd=cwd, text=_marked(text, d), cid=cid, new=True, prefs=prefs.clean(d.get("prefs")),
                      project=want if known else indexer.project_of(cwd))
    if res.get("error"):
        raise ValueError(res["error"])
    name = str(d.get("name") or "").strip()[:90]
    if name:                    # своё название чата — тем же путём, что «Переименовать»
        bridge.call("edit", chat=chat, fields={"name": name})
        indexer.nudge()
    return {**res, "chat": chat, "name": name or item["name"]}


def _helper_id(con):
    """id чата «Помощник», пока он жив: не в корзине и не в архиве."""
    try:
        chat = json.loads(HELPER_FILE.read_text(encoding="utf-8"))["chat"]
    except (OSError, ValueError, KeyError, TypeError):
        return ""
    r = con.execute("SELECT trash, archive FROM chats WHERE id=?", (chat,)).fetchone()
    if r:
        return "" if r["trash"] or r["archive"] else chat
    return chat if chat in indexer.journal_files() else ""


def helper_get(con, q=None):
    return {"chat": _helper_id(con), "owner": helpdoc.source() is not None}


def helper_send(con, d):
    """Вопрос Помощнику: чат один на компьютер, создаётся с первым сообщением. Папку и права выбирает только сам компьютер."""
    text, cid = _text(d), str(d.get("cid") or "")[:40]
    with _helper_lock:
        chat = _helper_id(con)
        if chat:
            return send(con, {**d, "chat": chat})
        chat, owner = str(uuid.uuid4()), helpdoc.source() is not None
        res = bridge.call("send", sid=chat, cwd=str(helpdoc.folder()), text=_marked(text, d), cid=cid, new=True, helper=True,
                          prefs={"full": True} if owner else {}, project="Пульт", name=helpdoc.NAME)
        if res.get("error"):
            raise ValueError(res["error"])
        HELPER_FILE.write_text(json.dumps({"chat": chat}), encoding="utf-8")
    bridge.call("edit", chat=chat, fields={"name": helpdoc.NAME, "pin": True})
    indexer.nudge()
    return {**res, "chat": chat}


def _sid_of(con, d):
    chat = str(d.get("chat") or "")
    r = chat_row(con, chat)
    return r["last_sid"] if r else chat


def stop(con, d):
    res = bridge.call("stop", sid=_sid_of(con, d))
    if res.get("error"):
        raise ValueError(res["error"])
    if res.get("pend"):         # неотправленное вернётся в поле ввода — без служебных пометок
        res["pend"] = rules.BLOCK.sub("", res["pend"])
    return res


# ---------- вложения ----------
def upload_check(headers, n):
    """Проверки до чтения тела. Возвращает (id загрузки, смещение, последний ли кусок, имя)."""
    uid = headers.get("X-Upload-Id", "")
    try:
        offset = int(headers.get("X-Offset", ""))
    except ValueError:
        raise ValueError("плохой запрос")
    if not re.fullmatch(r"[a-z0-9]{8,40}", uid) or offset < 0 or not 0 < n <= CHUNK_MAX:
        raise ValueError("плохой кусок файла")
    if shutil.disk_usage(Path.home()).free < n + KEEP_FREE:
        raise ValueError("На диске компа мало места.")
    return uid, offset, headers.get("X-Last") == "1", headers.get("X-Name", "")


def sweep_photos():
    """Удаляет фото из временной папки старше суток. Трогает только свою папку."""
    old = time.time() - PHOTO_TTL
    for f in PHOTOS.glob("*") if PHOTOS.is_dir() else []:
        try:
            if f.is_file() and f.stat().st_mtime < old:
                f.unlink()
        except OSError:
            pass


def upload(stream, n, uid, offset, last, name):
    import urllib.parse
    PHOTOS.mkdir(parents=True, exist_ok=True)
    part = PHOTOS / f".{uid}.part"
    if offset > (part.stat().st_size if part.exists() else 0):
        raise ValueError("Кусок файла не по порядку, загрузи заново.")
    with open(part, "r+b" if part.exists() else "wb") as f:
        f.seek(offset)
        left = n
        while left:
            data = stream.read(min(left, 2**20))
            if not data:
                raise ValueError("связь оборвалась")
            f.write(data)
            left -= len(data)
        f.truncate(offset + n)
    if not last:
        return {"ok": True}
    clean = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", Path(urllib.parse.unquote(name).replace("\\", "/")).name)[:150] or "file"
    folder = PHOTOS if Path(clean).suffix.lower() in PHOTO_EXT else INBOX
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / f"{dt.datetime.now():%Y-%m-%d_%H-%M-%S}_{clean}"
    for i in range(2, 100):
        if not target.exists():
            break
        target = folder / f"{dt.datetime.now():%Y-%m-%d_%H-%M-%S}_{i}_{clean}"
    shutil.move(part, target)
    return {"ok": True, "path": str(target), "mb": round(target.stat().st_size / 2**20, 1)}


# ---------- страницы выбора: чат кладёт vybor/<id>.json, ответ — vybor/<id>.answer.json ----------
def _read_json(f):
    try:
        return json.loads(f.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        return None


def _vybor_dir(vid):
    """Где лежит страница: своя папка, иначе папка прежнего пульта (ответ пишем туда же — старый чат его ждёт там)."""
    own = VYBOR / f"{vid}.json"
    return OLD_VYBOR if not own.exists() and (OLD_VYBOR / own.name).exists() else VYBOR


def _page(vid):
    if not VYBOR_ID.match(vid):
        raise ValueError("Неверное имя страницы выбора.")
    page = _read_json(_vybor_dir(vid) / f"{vid}.json")
    if not isinstance(page, dict) or not isinstance(page.get("questions"), list):
        raise ValueError("Страница выбора не найдена или записана с ошибкой.")
    return page


def links_get(_=None):
    """Ссылки, сохранённые в прежнем пульте: телефон забирает их себе один раз."""
    out = []
    for x in auth.load_meta().get("links") or []:
        if isinstance(x, dict) and str(x.get("url", "")).startswith(("http://", "https://")):
            out.append({"url": x["url"], "title": str(x.get("title") or ""), "folder": str(x.get("cat") or "")})
    return {"items": out}


def vybor_get(con, q):
    vid = str(q.get("id") or "")
    page = _page(vid)
    ans = _read_json(_vybor_dir(vid) / f"{vid}.answer.json")
    return {"id": vid, "page": page, "answer": ans if isinstance(ans, dict) else {}}


def vybor_save(con, d):
    vid = str(d.get("id") or "")
    _page(vid)
    a = d.get("answer") if isinstance(d.get("answer"), dict) else {}
    a["at"] = time.time()
    body = json.dumps(a, ensure_ascii=False, indent=1)
    if len(body) > 200_000:
        raise ValueError("Слишком большой ответ.")
    folder = _vybor_dir(vid)
    tmp = folder / f"{vid}.answer.tmp"
    tmp.write_text(body, encoding="utf-8")
    os.replace(tmp, folder / f"{vid}.answer.json")
    return {"ok": True}


@functools.lru_cache(maxsize=200)
def _small(path, mtime, ctype):
    """Лёгкая копия картинки для телефона: JPEG до 1400 px; не вышло или не меньше — оригинал."""
    raw = Path(path).read_bytes()
    try:
        from PIL import Image
        im = Image.open(io.BytesIO(raw))
        if getattr(im, "is_animated", False):
            return raw, ctype
        im.thumbnail((1400, 1400))
        if im.mode != "RGB":
            im = im.convert("RGBA")
            bg = Image.new("RGB", im.size, "white")
            bg.paste(im, mask=im.getchannel("A"))
            im = bg
        out = io.BytesIO()
        im.save(out, "JPEG", quality=78, optimize=True, progressive=True)
    except Exception:
        return raw, ctype
    return (out.getvalue(), "image/jpeg") if out.tell() < len(raw) else (raw, ctype)


def vybor_image(q):
    """Только картинка, названная в самой странице выбора: путь из запроса не принимается."""
    page = _page(str(q.get("id") or ""))
    try:
        qi, oi = int(q["q"]), int(q["o"])
        if qi < 0 or oi < 0:
            raise ValueError
        f = Path(str(page["questions"][qi]["options"][oi]["img"]))
        ctype = IMAGES[f.suffix.lower()]
        if f.stat().st_size > IMAGE_MAX:
            raise ValueError
        return _small(str(f), f.stat().st_mtime_ns, ctype)
    except (KeyError, IndexError, TypeError, ValueError, OSError):
        raise ValueError("нет картинки")
