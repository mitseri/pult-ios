"""Индексатор журналов: читает каждый журнал только с прошлого смещения и складывает ленту в базу.

Журналы (~/.claude/projects/*/*.jsonl) и desk_meta.json только читаются.
Чат = цепочка сессий: переезд добавляет сессию в конец цепочки, id чата (первая сессия) не меняется.
"""
import datetime as dt
import hashlib
import json
import os
import queue
import re
import threading
import time
from pathlib import Path

import psutil

import auth
import db
import moves
from paths import DATA
import rules

PROJECTS = Path.home() / ".claude" / "projects"
READ_FILE = auth.ROOT / "desk_read.json"
OWN_FILE = DATA / "own.json"             # переезды и новые чаты нового ядра (пишет runner.py)
CHAT_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
SEAM_MARKS = ("[служебное от пульта: продолжение]", "[служебное от пульта] Продолжаем работу из прошлого чата",
              "[служебное от пульта] Этот чат стал очень большим")
TOOL_NAMES = {"Bash": "Команда", "PowerShell": "Команда", "Edit": "Правит файл", "Write": "Пишет файл", "Read": "Читает",
              "Grep": "Ищет", "Glob": "Ищет файлы", "Agent": "Помощник"}
KEEP_TYPES = (b"user", b"assistant", b"attachment", b"custom-title", b"ai-title")
SERVICE_FIRST = ("Ответь одним словом", "Вызови инструмент vidIQ")     # разовые проверки бота — не чаты
SCAN_EVERY = 1.0
SESSIONS = Path.home() / ".claude" / "sessions"       # здесь Claude Code сам пишет состояние каждого процесса
STOP_REASONS = ("end_turn", "stop_sequence", "max_tokens", "refusal")
TRASH_FILE = auth.ROOT / "trash.json"
_hide_lock = threading.Lock()
LIST_SQL = ("SELECT id, last_sid, title, project, folder, pin, archive, sessions, msgs, last_at, last_text, last_who, read_at, ctx, state, note, ask "
            "FROM chats WHERE trash=0 AND service=0 AND msgs>0")

state = {"rev": 0, "total": 0, "done": 0, "ready": False, "error": ""}
_wake = threading.Event()


def ts(s):
    try:
        return dt.datetime.fromisoformat(str(s).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


# Это пишет не пользователь: отчёты помощников, письма других чатов, команды старого пульта.
NOISE = ("<task-notification", "<cross-session-message", "<agent-message", "<browser_instruction", "<system-reminder",
         "[служебное от пульта")
PASTED = re.compile(r"</?pasted_content\b[^>]*>")     # вставленный текст — часть сообщения, прячем только метки


def user_text(rec):
    if rec.get("isMeta") or rec.get("isCompactSummary"):
        return ""
    c = (rec.get("message") or {}).get("content")
    if isinstance(c, list):
        c = " ".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
    if not isinstance(c, str):
        return ""
    c = PASTED.sub("", rules.BLOCK.sub("", c)).strip()      # подмешанные правила в ленте не показываем
    if c.startswith("<") or c.startswith("Caveat:"):
        return ""
    return c


def tool_line(part):
    i = part.get("input") or {}
    if not isinstance(i, dict):
        i = {}
    what = i.get("description") or i.get("pattern") or i.get("prompt") or i.get("url") or ""
    if i.get("file_path"):
        what = Path(str(i["file_path"])).name
    name = TOOL_NAMES.get(part.get("name"), part.get("name") or "")
    if name.startswith("mcp__"):
        name = name.split("__")[-1]
    return f"{name}: {what}".strip(": ")[:160]


def rec_key(rec, at, extra=""):
    u = rec.get("uuid")
    if not u:
        body = json.dumps(rec.get("message") or rec.get("attachment") or "", ensure_ascii=False)[:400]
        u = "h" + hashlib.sha1((str(at) + body).encode("utf-8")).hexdigest()[:16]
    return f"{u}{extra}"


def wanted(raw):
    """Быстрый отсев по сырой строке: служебные записи и огромные результаты инструментов не разбираем."""
    if raw.startswith(b'{"type":"'):
        if raw[9:32].split(b'"', 1)[0] not in KEEP_TYPES:
            return False
    elif b'"user"' not in raw and b'"assistant"' not in raw and b"queued_command" not in raw:
        return False
    if len(raw) > 150_000 and b'"tool_result"' in raw and b'"type":"text","text"' not in raw[:3000]:
        return False
    return True


def index_file(con, sid, path, st):
    """Дочитывает один журнал с сохранённого смещения. True — в базе что-то изменилось."""
    s = con.execute("SELECT * FROM sessions WHERE sid=?", (sid,)).fetchone()
    if s is None:
        con.execute("INSERT INTO sessions(sid, path) VALUES(?, ?)", (sid, str(path)))
        s = con.execute("SELECT * FROM sessions WHERE sid=?", (sid,)).fetchone()
    s = dict(s)
    if st.st_size < s["offset"]:            # журнал стал короче — переписан; разбираем заново
        con.execute("DELETE FROM messages WHERE sid=?", (sid,))
        s.update(offset=0, cwd="", first_text="", first_at=0, last_at=0, last_text="", last_who="", msgs=0, ctx=0, hide="", entry="", jtitle="", atitle="", state="", note="")
    if st.st_size == s["offset"]:
        if s["size"] != st.st_size or s["path"] != str(path):
            con.execute("UPDATE sessions SET size=?, mtime=?, path=? WHERE sid=?", (st.st_size, st.st_mtime, str(path), sid))
        return False

    new = []                # новые строки ленты: [key, who, text, at, mid, n]
    tool_db = None          # последняя строка ленты в базе, если это блок действий — новые действия дописываются в неё
    last = con.execute("SELECT id, who, text, n FROM messages WHERE sid=? ORDER BY id DESC LIMIT 1", (sid,)).fetchone()
    if last and last["who"] == "tool":
        tool_db = {"id": last["id"], "items": json.loads(last["text"]), "n": last["n"], "dirty": False}
    hide = s["hide"]
    pos = s["offset"]

    def add(key, who, text, at, mid=0):
        nonlocal tool_db
        tool_db = None
        new.append([key, who, text, at, mid, 0])
        if who != "tool":
            s["msgs"] += 1
            s.update(last_at=at or s["last_at"], last_who=who, last_text=re.sub(r"[*#`]+", "", text[:300]).replace("\n", " ").strip()[:160])

    with open(path, "rb") as f:
        f.seek(pos)
        for raw in f:
            if not raw.endswith(b"\n"):
                break               # строка ещё дописывается — заберём в следующий раз
            pos += len(raw)
            if not wanted(raw):
                continue
            try:
                rec = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(rec, dict) or rec.get("isSidechain"):
                continue
            t = rec.get("type")
            at = ts(rec.get("timestamp", ""))
            if t in ("custom-title", "ai-title"):
                s["jtitle"] = str(rec.get("customTitle") or s["jtitle"])[:90]
                s["atitle"] = str(rec.get("aiTitle") or s["atitle"])[:90]
                continue
            if not s["cwd"] and rec.get("cwd"):
                s["cwd"] = str(rec["cwd"])[:300]
            if not s["entry"] and rec.get("entrypoint"):
                s["entry"] = str(rec["entrypoint"])[:40]
            if t == "user":
                text = user_text(rec)
                if not text:
                    continue
                hide = "ask" if text.startswith(SEAM_MARKS[2]) else "cont" if text.startswith(SEAM_MARKS) else ""
                if hide:
                    continue        # служебное сообщение переезда — в ленте его нет
                if text.startswith(NOISE):
                    s.update(state="working", note="")
                    continue
                if text.startswith("[Request interrupted"):
                    s.update(state="idle", note="")
                    continue        # остановка пользователем — это событие, а не сообщение
                s.update(state="working", note="")
                if not s["first_text"]:
                    s.update(first_text=text[:200], first_at=at)
                add(rec_key(rec, at), "me", text[:20000], at)
            elif t == "attachment":
                a = rec.get("attachment") or {}
                if a.get("type") != "queued_command":
                    continue
                pr = a.get("prompt")
                text = pr if isinstance(pr, str) else " ".join(x.get("text", "") for x in pr if isinstance(x, dict)) if isinstance(pr, list) else ""
                text = PASTED.sub("", rules.BLOCK.sub("", text)).strip()
                if text:
                    hide = ""
                    s.update(state="working", note="")
                    if not text.startswith(NOISE):
                        add(rec_key(rec, at), "me", text[:20000], at, 1)
            elif t == "assistant":
                msg = rec.get("message") or {}
                if rec.get("isApiErrorMessage"):
                    err = " ".join(str(p.get("text") or "") for p in msg.get("content") or [] if isinstance(p, dict))
                    s.update(state="error", note=" ".join(err.split())[:200])
                else:
                    s.update(state="idle" if msg.get("stop_reason") in STOP_REASONS else "working", note="")
                u = msg.get("usage") or {}
                if u:
                    s["ctx"] = (u.get("input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)
                for pi, part in enumerate(msg.get("content") or []):
                    if not isinstance(part, dict):
                        continue
                    if part.get("type") == "text" and (part.get("text") or "").strip():
                        if hide == "ask" or (hide and len(part["text"].strip()) <= 12):
                            continue        # передача дел и «ок» после переезда
                        add(rec_key(rec, at, f":{pi}"), "claude", part["text"][:30000], at)
                    elif part.get("type") == "tool_use":
                        line = tool_line(part)
                        if new and new[-1][1] == "tool":
                            new[-1][2].append(line)
                            new[-1][5] += 1
                        elif tool_db and not new:
                            tool_db["items"].append(line)
                            tool_db["n"] += 1
                            tool_db["dirty"] = True
                        else:
                            tool_db = None
                            new.append([rec_key(rec, at, f":t{pi}"), "tool", [line], at, 0, 1])

    if tool_db and tool_db["dirty"]:
        con.execute("UPDATE messages SET text=?, n=? WHERE id=?",
                    (json.dumps(tool_db["items"][-12:], ensure_ascii=False), tool_db["n"], tool_db["id"]))
    for r in new:
        if r[1] == "tool":
            r[2] = json.dumps(r[2][-12:], ensure_ascii=False)
    con.executemany("INSERT INTO messages(sid, key, who, text, at, mid, n) VALUES(?,?,?,?,?,?,?)", [(sid, *r) for r in new])
    con.execute("UPDATE sessions SET path=?, size=?, offset=?, mtime=?, cwd=?, first_text=?, first_at=?, last_at=?, last_text=?, last_who=?, msgs=?, ctx=?, hide=?, entry=?, jtitle=?, atitle=?, state=?, note=? WHERE sid=?",
                (str(path), st.st_size, pos, st.st_mtime, s["cwd"], s["first_text"], s["first_at"], s["last_at"], s["last_text"], s["last_who"], s["msgs"], s["ctx"], hide, s["entry"], s["jtitle"], s["atitle"], s["state"], s["note"], sid))
    return True


# ---------- статусы ----------
def chat_state(s, proc, archived, unread, run=None):
    """Статус чата — автомат по событиям, без догадок по времени файла.
    proc — состояние живого процесса этой сессии (busy/idle/…) или None, если процесса нет;
    s["state"] — чем закончилась последняя запись журнала (working / idle / error)."""
    if archived:
        return "", ""
    if run and run[0] in ("queued", "working"):
        return run[0], ""                   # свой процесс: статус прямо из событий runner
    if run and run[0] == "error" and s["last_at"] <= run[2] + 1:
        return "error", run[1]              # пока в журнале нет ничего новее самой ошибки
    if proc == "busy":
        return "working", ""
    if s["state"] == "error":
        return "error", s["note"]
    if proc and proc != "idle":
        return "waiting_user", ""           # процесс жив и чего-то ждёт (например, разрешения)
    if s["state"] == "working" and not proc:
        return "stopped", ""                # ход не закончен, а процесса нет — прервано
    if s["state"] in ("idle", "working"):
        return ("waiting_user" if unread else "done"), ""
    return "", ""


_proc_cache = {}


def live_procs():
    """{id сессии: состояние} по файлам ~/.claude/sessions/<pid>.json; учитываются только живые процессы."""
    out, seen = {}, set()
    try:
        entries = [e for e in os.scandir(SESSIONS) if e.name.endswith(".json")]
    except OSError:
        return out
    for e in entries:
        seen.add(e.name)
        try:
            mt = e.stat().st_mtime_ns
            c = _proc_cache.get(e.name)
            if not c or c[0] != mt:
                j = json.loads(Path(e.path).read_text(encoding="utf-8"))
                c = _proc_cache[e.name] = (mt, int(j["pid"]), str(j["sessionId"]), str(j.get("status") or "idle"))
            if psutil.pid_exists(c[1]):
                out[c[2]] = "busy" if "busy" in (out.get(c[2]), c[3]) else c[3]
        except (OSError, ValueError, KeyError, TypeError):
            pass
    for name in [n for n in _proc_cache if n not in seen]:
        del _proc_cache[name]
    return out


# ---------- события ----------
subs = set()
_subs_lock = threading.Lock()
_inbox = queue.Queue()


def subscribe():
    q = queue.Queue(maxsize=300)
    with _subs_lock:
        subs.add(q)
    return q


def unsubscribe(q):
    with _subs_lock:
        subs.discard(q)


def publish(ev):
    with _subs_lock:
        for q in list(subs):
            try:
                q.put_nowait(ev)
            except queue.Full:          # окно не читает — отключаем, оно переподключится и заберёт список целиком
                subs.discard(q)


def submit(cmd):
    """Просьба что-то записать: пишет в базу только поток индексатора."""
    _inbox.put(cmd)
    _wake.set()


_run = {}                   # id сессии -> (состояние, пояснение, когда) от runner
_run_ver = 0


def set_run(sid, state, note=""):
    global _run_ver
    if state == "idle":
        _run.pop(sid, None)
    else:
        _run[sid] = (state, note, time.time())
    _run_ver += 1
    _wake.set()


def nudge():
    _wake.set()


def visible(con):
    return {r["id"]: dict(r) for r in con.execute(LIST_SQL)}


def refresh(con, meta, procs):
    """Пересобирает чаты и рассылает окнам только изменившиеся строки."""
    before = visible(con)
    rebuild_chats(con, meta, procs)
    con.commit()
    after = visible(con)
    changed = [c for i, c in after.items() if before.get(i) != c]
    gone = [i for i in before if i not in after]
    state["rev"] += 1
    if changed or gone:
        publish({"type": "chats", "rev": state["rev"], "items": changed, "gone": gone})


# ---------- цепочки ----------
def project_of(cwd):
    """С чем работает чат, если в настройках пульта проект не указан: по рабочей папке."""
    p = (cwd or "").replace("\\", "/").rstrip("/")
    name = p.rsplit("/", 1)[-1]
    home = Path.home().name.lower()
    return "" if not name or name.lower() in (home, "temp", "tmp", "users") or name.lower().startswith("tmp") else name


ASK_RX = re.compile(r"```(choices|vybor)\s*\n([\s\S]*?)```")
VYBOR_ID = re.compile(r"[\w\-]{1,60}")


def ask_of(text):
    """Вопрос из ответа Claude (блоки choices и vybor) для кнопок в «Ждут тебя»; правила — как parseChoices в окне."""
    found, pages = [], []
    for kind, body in ASK_RX.findall(text):
        try:
            o = json.loads(body)
        except ValueError:
            continue
        if not isinstance(o, dict):
            continue
        options = o.get("options")
        if kind == "choices" and isinstance(options, list) and options:
            found.append({"q": str(o.get("q") or ""), "multi": bool(o.get("multi")), "options": [str(x) for x in options[:12]]})
        elif kind == "vybor" and VYBOR_ID.fullmatch(str(o.get("id") or "")):
            pages.append({"id": str(o["id"]), "title": str(o.get("title") or "")})
    return json.dumps({"list": found[:4], "pages": pages[:4]}, ensure_ascii=False) if found or pages else ""


def last_ask(con, sid):
    """Вопрос, на который ещё не ответили: он в самом последнем сообщении сессии, и это сообщение Claude."""
    r = con.execute("SELECT who, text FROM messages WHERE sid=? AND who!='tool' ORDER BY id DESC LIMIT 1", (sid,)).fetchone()
    return ask_of(r["text"]) if r and r["who"] == "claude" else ""


def rebuild_chats(con, meta, procs=None):
    """Пересобирает цепочки и сводную таблицу чатов из сессий, настроек старого пульта и состояний процессов."""
    procs = procs or {}
    reads = {r["chat_id"]: r["at"] for r in con.execute("SELECT chat_id, at FROM reads")}
    own = load_own()
    mc = meta.get("chats") or {}
    oc = own.get("chats") or {}
    over = own.get("over") or {}            # имя, проект, закреп, архив, заданные в новом ядре
    hidden = hidden_ids()
    run = dict(_run)
    # переезды берём из всех источников по отдельности: один чат могли перевезти обе программы
    nxt, lost = moves.pick(meta.get("moved"), _read_json(auth.EXTERN_OWN).get("moved"), _read_json(OWN_FILE).get("moved"))
    kids = {}
    for sid, c in mc.items():
        if isinstance(c, dict) and c.get("from"):
            kids.setdefault(c["from"], []).append(sid)
    for old, ks in kids.items():            # переезд без записи в moved: единственный наследник архивного чата
        if old not in nxt and len(ks) == 1 and (mc.get(old) or {}).get("archive"):
            nxt[old] = ks[0]
    prev = {}
    for old, new in nxt.items():
        prev.setdefault(new, old)

    def chain_of(sid):
        root, seen = sid, {sid}
        while prev.get(root) and prev[root] not in seen:
            root = prev[root]
            seen.add(root)
        out, cur, seen = [root], root, {root}
        while nxt.get(cur) and prev.get(nxt[cur]) == cur and nxt[cur] not in seen:
            cur = nxt[cur]
            out.append(cur)
            seen.add(cur)
        return out

    try:
        rd = json.loads(READ_FILE.read_text(encoding="utf-8"))
        rd = rd if isinstance(rd, dict) else {}
    except (OSError, ValueError):
        rd = {}

    sess = {r["sid"]: dict(r) for r in con.execute("SELECT * FROM sessions")}
    chains, placed = {}, set()
    for sid in sess:
        if sid in placed:
            continue
        ch = chain_of(sid)
        placed.update(ch)
        chains[ch[0]] = ch
    con.execute("DELETE FROM chats")
    for root, ch in chains.items():
        have = [x for x in ch if x in sess]
        if not have:
            continue
        for i, x in enumerate(ch):
            if x in sess and (sess[x]["chat_id"] != root or sess[x]["seq"] != i):
                con.execute("UPDATE sessions SET chat_id=?, seq=? WHERE sid=?", (root, i, x))
        # настройки чата — из последней сессии цепочки, про которую знает старый пульт (переезд нового ядра их наследует)
        tail_sid = next((x for x in reversed(ch) if isinstance(mc.get(x), dict)), None)
        tail = mc[tail_sid] if tail_sid else {}
        # старый пульт (его сторож больших чатов) мог убрать в архив сессию, из которой чат уже переехал здесь, — сам чат жив
        left = bool(tail_sid) and tail_sid != ch[-1] and str(tail.get("name") or "").endswith(" · архив")
        title = ""
        for x in reversed(ch):
            n = str((mc.get(x) or {}).get("name") or (oc.get(x) or {}).get("name") or "").strip()
            if n:
                title = n.removesuffix(" · архив").strip()
                break
        if not title:
            title = next((sess[x][f] for f in ("jtitle", "atitle", "first_text") for x in reversed(have) if sess[x][f]), "")
            title = re.sub(r"\s+", " ", title)[:70] or "Без названия"
        project = str(tail.get("project") or "") or next((str(oc[x]["project"]) for x in reversed(ch) if (oc.get(x) or {}).get("project")), "") or next((p for p in (project_of(sess[x]["cwd"]) for x in reversed(have)) if p), "")
        ov = over.get(root) or {}
        title = ov.get("name") or title
        project = ov["project"] if "project" in ov else project
        pin = bool(ov["pin"] if "pin" in ov else tail.get("pin"))
        archive = bool(ov["archive"] if "archive" in ov else tail.get("archive") and not left)
        newest = max(have, key=lambda x: sess[x]["last_at"])
        desk = any((mc.get(x) or {}).get("desk") or x in oc for x in ch)
        first = next((sess[x]["first_text"] for x in have if sess[x]["first_text"]), "")
        service = not desk and (sess[have[0]]["entry"] == "sdk-cli" or any(p in first for p in SERVICE_FIRST))
        if root in lost and sum(sess[x]["msgs"] for x in have) <= 1 and not first:
            service = True                  # пустая ветка двойного переезда: кроме передачи дел там ничего
        read_at = max(max((float(rd.get(x) or 0) for x in ch if isinstance(rd.get(x), (int, float))), default=0.0), reads.get(root) or 0.0)
        last_at = sess[newest]["last_at"]
        state, note = chat_state(sess[have[-1]], procs.get(have[-1]), archive, last_at > read_at + 1 and sess[newest]["last_who"] == "claude", run.get(ch[-1]))
        con.execute("INSERT INTO chats(state, note, service, id, title, project, folder, pin, archive, trash, desk, last_sid, sessions, msgs, last_at, last_text, last_who, read_at, ctx, ask) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (state, note, int(service), root, title[:90], project[:60], str(tail.get("folder") or ""), int(pin), int(archive),
                     int(bool(tail.get("trash")) or root in hidden), int(desk), have[-1], len(have),
                     sum(sess[x]["msgs"] for x in have), sess[newest]["last_at"], sess[newest]["last_text"], sess[newest]["last_who"],
                     read_at, sess[have[-1]]["ctx"], "" if archive else last_ask(con, have[-1])))


def _read_json(f):
    try:
        j = json.loads(f.read_text(encoding="utf-8"))
        return j if isinstance(j, dict) else {}
    except (OSError, ValueError):
        return {}


def hidden_ids():
    """Чаты удалённых проектов."""
    try:
        j = json.loads(TRASH_FILE.read_text(encoding="utf-8"))
        return set(j) if isinstance(j, list) else set()
    except (OSError, ValueError):
        return set()


def hide(ids):
    with _hide_lock:
        tmp = TRASH_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(sorted(hidden_ids() | set(ids))), encoding="utf-8")
        tmp.replace(TRASH_FILE)


def load_own():
    """Свои чаты и переезды; если на ПК есть личный пульт — плюс его (своё важнее). Без этого его чаты считались бы служебными."""
    out = _read_json(auth.EXTERN_OWN)
    for k, v in _read_json(OWN_FILE).items():
        out[k] = {**out[k], **v} if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out


# ---------- цикл ----------
def journal_files():
    out = {}
    try:
        dirs = [d for d in os.scandir(PROJECTS) if d.is_dir()]
    except OSError:
        return out
    for d in dirs:
        try:
            for e in os.scandir(d.path):
                if e.name.endswith(".jsonl") and CHAT_ID.fullmatch(e.name[:-6]):
                    out[e.name[:-6]] = (Path(e.path), e.stat())
        except OSError:
            pass
    return out


def _mtime(p):
    try:
        return p.stat().st_mtime
    except OSError:
        return 0


def run():
    """Поток индексатора: единственный, кто пишет в базу."""
    con = db.init()
    seen_meta, meta, procs, seen_run = None, {}, {}, 0
    while True:
        try:
            wrote = False
            while not _inbox.empty():
                cmd = _inbox.get_nowait()
                if cmd[0] == "read":
                    con.execute("INSERT INTO reads(chat_id, at) VALUES(?, ?) ON CONFLICT(chat_id) DO UPDATE SET at=max(at, excluded.at)", cmd[1:])
                    wrote = True
            files = journal_files()
            known = {r["sid"]: (r["offset"], r["size"]) for r in con.execute("SELECT sid, offset, size FROM sessions")}
            todo = [(sid, p, st) for sid, (p, st) in files.items() if known.get(sid, (-1, -1))[0] != st.st_size]
            todo.sort(key=lambda x: -x[2].st_mtime)         # свежие чаты первыми
            if not state["ready"]:
                state.update(total=len(files), done=len(files) - len(todo))
            changed, shown = False, time.time()
            for sid, p, st in todo:
                try:
                    changed |= index_file(con, sid, p, p.stat())
                    con.commit()
                except OSError:
                    con.rollback()
                if not state["ready"]:
                    state["done"] += 1
                    if time.time() - shown > 3:             # при первом разборе список наполняется по ходу
                        refresh(con, meta or auth.load_meta() or {}, procs)
                        publish({"type": "index", "state": dict(state)})
                        shown = time.time()
            gone = [sid for sid in known if sid not in files]
            for sid in gone:                                # журнал удалён — убираем и его ленту
                con.execute("DELETE FROM messages WHERE sid=?", (sid,))
                con.execute("DELETE FROM sessions WHERE sid=?", (sid,))
            if seen_run != _run_ver:
                seen_run, changed = _run_ver, True
            mark = (_mtime(auth.META_FILE), _mtime(READ_FILE), _mtime(OWN_FILE), _mtime(auth.EXTERN_OWN), _mtime(TRASH_FILE))
            if mark != seen_meta:
                m = auth.load_meta()
                if m is not None:
                    meta, seen_meta, changed = m, mark, True
            now_procs = live_procs()
            if now_procs != procs:
                procs, changed = now_procs, True
            first = not state["ready"]
            if changed or gone or wrote or first:
                refresh(con, meta, procs)
            state.update(ready=True, error="")
            if first:
                publish({"type": "index", "state": dict(state)})
        except Exception as e:      # индексатор не должен умирать: ошибка видна на странице, следующий круг повторит
            try:
                con.rollback()
            except Exception:
                pass
            state["error"] = f"{type(e).__name__}: {e}"[:300]
        _wake.wait(SCAN_EVERY)
        _wake.clear()


def start():
    threading.Thread(target=run, daemon=True, name="indexer").start()
