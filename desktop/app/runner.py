"""Держатель процессов Claude нового ядра. Отдельный процесс: перезапуск страницы и API не обрывает ответы.

Связь с сервером — именованный канал Windows с проверкой ключа, только JSON.
Своё состояние (переезды, модели, новые чаты) — в own.json; desk_meta.json и rc_settings.json только читаются.
"""
import hashlib
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
import uuid
from multiprocessing import AuthenticationError
from multiprocessing.connection import Client, Listener
from pathlib import Path

import psutil

import auth
import helpdoc
import moves
import prefs
import rules

from paths import DATA, WIN, claude_path

HERE = Path(__file__).resolve().parent
OWN_FILE = DATA / "own.json"
LOG = DATA / "core.log"
PIPE = r"\\.\pipe\pult-runner" if WIN else str(DATA / "runner.sock")
CLAUDE = claude_path()
SESSIONS = Path.home() / ".claude" / "sessions"
PROJECTS = Path.home() / ".claude" / "projects"
SETTINGS = auth.ROOT / "rc_settings.json"
NO_WINDOW = 0x08000000 if WIN else 0

RUN_MAX = 4                 # столько ответов идёт одновременно; остальные ждут в очереди
PROC_MAX = 6                # столько процессов держим всего (простаивающие вытесняются)
IDLE_CLOSE = 90 * 60        # простой, после которого процесс закрывается
STOP_WAIT = 10              # «Стоп» не послушался за столько секунд — убиваем процесс
ROLL_DEFAULT = 120_000
COMPACT_WINDOW = 165_000    # длинный ответ: Claude сам сжимает историю примерно на 132 тыс. (окно минус запас 33 тыс.)
BASH_OUTPUT = 12_000        # столько знаков вывода команды попадает в историю чата, остальное обрезается
ROLL_PAUSE = 30 * 60        # только что переехавший чат не переносим снова
ROLL_QUIET = 60             # писали во время ответа — переезд после такой тишины, чтобы не перебить дописанное
SENT_KEEP = 600
SAVE_TRIES = 20             # попытки записать own.json (с паузой 0,05 с)

SEAM_CONT = "[служебное от пульта: продолжение]"
HANDOFF_ASK = ("[служебное от пульта] Этот чат стал очень большим и дорогим. Напиши передачу дел для нового чата: цель, что уже сделано, "
               "важные решения и правила пользователя, какие файлы и где, что делать дальше, открытые вопросы. "
               "Если в этом чате создавались повторяющиеся задания (CronCreate) и они не удалены (CronDelete) — добавь в конец раздел «Расписание:» "
               "и для каждого задания строку: cron | полный текст prompt дословно. Только текст передачи, без вступлений.")

L = threading.RLock()
PROCS = {}                  # id сессии -> Proc
QUEUE = []                  # ждущие запуска: {"sid", "cwd", "new", "texts"}
STATES = {}                 # id сессии -> {"state", "note"}; idle здесь не хранится
SENT = {}                   # (сессия, cid) -> (время, ответ): повтор того же сообщения не уходит дважды
WATCHERS = set()
stopping_runner = threading.Event()
own_dirty = False           # own.json не записался — ждёт повтора


def log(msg):
    try:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%d.%m.%Y %H:%M:%S')}  runner: {msg}\n")
    except OSError:
        pass


def authkey():
    k = auth.main_key()
    if not k:
        raise RuntimeError("нет ключа пульта")
    return hashlib.sha256(b"pult-core2-runner:" + k.encode()).digest()


# ---------- своё состояние ----------
def load_own():
    try:
        j = json.loads(OWN_FILE.read_text(encoding="utf-8"))
        if isinstance(j, dict):
            for k in ("chats", "moved", "over", "defaults", "resume"):
                j.setdefault(k, {})
            return j
    except OSError:
        pass
    except ValueError:
        log("own.json повреждён — отложен в own.json.bad")
        os.replace(OWN_FILE, OWN_FILE.with_suffix(".json.bad"))
    return {"chats": {}, "moved": {}, "over": {}, "defaults": {}}


OWN = {"chats": {}, "moved": {}, "over": {}, "defaults": {}, "resume": {}}


def save_own():
    """Сервер может в этот миг читать own.json, и Windows не даёт его заменить: повторяем, а вызвавшего не роняем —
    иначе переезд обрывается на полпути и чат «думает» вечно. Не вышло — допишет ticker."""
    global own_dirty
    tmp = OWN_FILE.with_suffix(".tmp")
    data = json.dumps(OWN, ensure_ascii=False, indent=1)
    for _ in range(SAVE_TRIES):
        try:
            tmp.write_text(data, encoding="utf-8")
            os.replace(tmp, OWN_FILE)
            own_dirty = False
            return True
        except OSError as e:
            err = e
            time.sleep(0.05)
    if not own_dirty:
        log(f"own.json не записался, попробую ещё: {type(err).__name__}: {err}")
    own_dirty = True
    return False


def own_chat(sid):
    return OWN["chats"].setdefault(sid, {})


def extern_own():
    """own.json личного пульта (только чтение): какие чаты он ведёт и куда переносил."""
    try:
        j = json.loads(auth.EXTERN_OWN.read_text(encoding="utf-8"))
        return j if isinstance(j, dict) else {}
    except (OSError, ValueError):
        return {}


def extern_runs():
    """Работает ли сейчас runner личного пульта."""
    for p in psutil.process_iter(["cmdline"]):
        if any(a.replace("\\", "/").endswith("remote-control/core2/runner.py") for a in p.info["cmdline"] or ()):
            return True
    return False


def foreign_owns(sid):
    """Переезд этого чата — дело личного пульта: он его уже перевёз, или это его чат и он работает.
    Иначе обе программы перевезут один чат, и разговор раздвоится."""
    ext = extern_own()
    moved = ext.get("moved") or {}
    if sid in moved:
        return True
    ours = sid in (ext.get("chats") or {}) or any((v or {}).get("to") == sid for v in moved.values())
    return ours and extern_runs()


def follow(sid):
    """Свежая сессия чата с учётом переездов обеих программ."""
    nxt = moves.pick(extern_own().get("moved"), OWN["moved"])[0]
    seen = {sid}
    while True:
        to = nxt.get(sid)
        if not to or to in seen:
            return sid
        sid = to
        seen.add(sid)


def old_meta():
    return auth.load_meta() or {}


def prefs_of(sid):
    return prefs.of(OWN, sid, old_meta())


def roll_settings():
    st = {"on": (old_meta().get("roll") or {}).get("on", True), **(OWN.get("roll") or {})}
    return bool(st.get("on", True)), int(st.get("limit") or ROLL_DEFAULT)


def permission_mode():
    try:
        return json.loads(SETTINGS.read_text(encoding="utf-8-sig")).get("permissionMode") or "default"
    except (OSError, ValueError):
        return "default"


# ---------- события ----------
def emit(ev):
    for q in list(WATCHERS):
        try:
            q.put_nowait(ev)
        except queue.Full:
            WATCHERS.discard(q)


def set_state(sid, state, note=""):
    if state == "idle":
        STATES.pop(sid, None)
    else:
        STATES[sid] = {"state": state, "note": note}
    emit({"type": "run", "sid": sid, "state": state, "note": note})


# ---------- чужие процессы того же чата ----------
def own_pids():
    out = set()
    for pr in list(PROCS.values()):
        out.add(pr.p.pid)
        try:
            out |= {c.pid for c in psutil.Process(pr.p.pid).children(recursive=True)}
        except psutil.Error:
            pass
    return out


def foreign(sid):
    """Кто ещё держит эту сессию: старый пульт, VS Code, телефон. None — никто."""
    mine = None
    try:
        files = list(SESSIONS.glob("*.json"))
    except OSError:
        return None
    for f in files:
        try:
            j = json.loads(f.read_text(encoding="utf-8", errors="replace"))
            if j.get("sessionId") != sid:
                continue
            mine = own_pids() if mine is None else mine
            if j["pid"] in mine:
                continue
            p = psutil.Process(j["pid"])
            if not p.name().lower().startswith("claude"):
                continue
            cmd = p.cmdline()
            parent = p.parent()
            old_pult = bool(parent and "-p" in cmd and "--input-format" in cmd and any(
                a.replace("\\", "/").endswith(("rc_bot.py", "remote-control/core2/runner.py")) for a in parent.cmdline()))
            # процесс пульта без хозяина: программу перезапустили посреди ответа, писать в него уже некому
            lost = bool(parent is None and "-p" in cmd and "--input-format" in cmd)
            return {"proc": p, "old_pult": old_pult, "lost": lost, "idle": j.get("status") == "idle"}
        except (OSError, ValueError, KeyError, TypeError, psutil.Error):
            pass
    return None


def kill_tree(pid):
    try:
        p = psutil.Process(pid)
        for c in p.children(recursive=True) + [p]:
            try:
                c.kill()
            except psutil.Error:
                pass
    except psutil.Error:
        pass


def claim(sid):
    """Можно ли писать в чат. None — можно, иначе ответ с отказом."""
    f = foreign(sid)
    if not f:
        return None
    if f["lost"]:
        if not f["idle"]:
            return {"error": "Чат доделывает ответ, начатый до перезапуска программы. Подожди, пока закончит, или нажми «Стоп» — и отправь ещё раз."}
        kill_tree(f["proc"].pid)
        log(f"чат {sid[:8]}: убран процесс, оставшийся без хозяина")
        return None
    if not f["old_pult"]:
        return {"error": "Этот чат сейчас открыт в другом окне (VS Code или телефон). Закрой его там — и пиши отсюда."}
    if not f["idle"]:
        return {"error": "Этот чат сейчас отвечает в старом пульте. Подожди, пока закончит, и отправь ещё раз."}
    # старый пульт простаивает — забираем чат сразу: написать отсюда и есть просьба его перенять
    kill_tree(f["proc"].pid)
    log(f"чат {sid[:8]} перенят у старого пульта")
    return None


def journal_of(sid):
    return next(iter(PROJECTS.glob(f"*/{sid}.jsonl")), None)


def last_uuid(sid):
    f = journal_of(sid)
    if not f:
        return None
    try:
        with open(f, "rb") as h:
            h.seek(max(0, f.stat().st_size - 512 * 1024))
            lines = h.read().splitlines()
    except OSError:
        return None
    for raw in reversed(lines):
        try:
            r = json.loads(raw)
        except ValueError:
            continue
        if isinstance(r, dict) and r.get("type") == "assistant" and not r.get("isSidechain"):
            return r.get("uuid")
    return None


# ---------- лимит ----------
LIMITS = DATA / "limits.json"


def limits_put(info):
    """Свежий лимит из ответа Claude — в тот же limits.json, что пишет строка состояния."""
    try:
        win = info.get("unifiedWindows") or {}
        if not win and info.get("rateLimitType"):
            win = {info["rateLimitType"]: {"utilization": info.get("utilization"), "resetsAt": info.get("resetsAt")}}
        got = {}
        for key in ("five_hour", "seven_day"):
            w = win.get(key) or {}
            u = w.get("utilization")
            if u is not None:
                got[key] = {"used_percentage": round(float(u) * 100) if float(u) <= 1 else round(float(u)), "resets_at": w.get("resetsAt")}
        if not got:
            return
        try:
            old = json.loads(LIMITS.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            old = {}
        new = {"at": time.time(), **{k: got.get(k) or old.get(k) for k in ("five_hour", "seven_day")}}
        tmp = LIMITS.with_suffix(".core2.tmp")
        tmp.write_text(json.dumps(new), encoding="utf-8")
        os.replace(tmp, LIMITS)
    except (OSError, ValueError, TypeError, AttributeError) as e:
        log(f"лимит: {e}")


# ---------- автопродолжение после сброса лимита ----------
LIMIT_TEXT = re.compile(r"hit your [\w\s-]{0,24}limit|usage limit reached|limit reached\||out of (extra )?usage", re.I)
RESUME_ASK = ("[служебное от пульта] Лимит Claude сбросился. Продолжай незаконченное с того места, где остановился: "
              "сначала проверь, что уже успело сделаться, ничего не повторяй зря.")
RESUME_RETRY = 3600          # время сброса неизвестно — пробуем снова через час


def epoch(v):
    try:
        v = float(v)
    except (TypeError, ValueError):
        return 0
    return v / 1000 if v > 1e12 else v


def reset_time(seen, note):
    """Когда снимется лимит: из события Claude, из текста ошибки или из limits.json."""
    now = time.time()
    m = re.search(r"limit reached\|(\d{9,13})", note)
    found = [epoch(seen), epoch(m.group(1)) if m else 0]
    if not any(t > now for t in found):
        try:
            j = json.loads(LIMITS.read_text(encoding="utf-8"))
            found = [epoch(w.get("resets_at")) for w in (j.get("five_hour"), j.get("seven_day"))
                     if w and (w.get("used_percentage") or 0) >= 99]
        except (OSError, ValueError, AttributeError, TypeError):
            found = []
    later = [t for t in found if t > now]
    return max(later) if later else now + RESUME_RETRY


def drop_resume(sid):
    if OWN["resume"].pop(sid, None):
        save_own()


def resume_due():
    """Пора продолжить чаты, остановленные лимитом."""
    for sid, job in list(OWN["resume"].items()):
        if time.time() < job.get("at", 0):
            continue
        drop_resume(sid)
        try:
            res = cmd_send({"sid": sid, "cwd": job.get("cwd", ""), "text": RESUME_ASK})
        except OSError as e:
            res = {"error": str(e)}
        log(f"чат {sid[:8]}: автопродолжение после лимита — {res.get('error') or res.get('need') or 'отправлено'}")


# ---------- процесс ----------
class Proc:
    def __init__(self, sid, cwd, new):
        self.sid, self.cwd = sid, cwd
        self.prefs = prefs_of(sid)
        self.model = self.prefs["model"]
        c = OWN["chats"].get(sid) or {}
        self.themes = list(c.get("themes") or [])
        extra = "\n\n".join(x for x in (rules.access(self.prefs), rules.body(self.themes)) if x)
        effort = ["--effort", self.prefs["effort"]] if self.prefs["effort"] else []
        tools, mode = ["--chrome"], permission_mode()
        system = rules.HINT + ("\n\n" + extra if extra else "")
        if c.get("helper"):         # «Помощник»: владельцу — всё, остальным — ни одного инструмента, что бы ни стояло в галочках
            owner = helpdoc.source() is not None
            if owner:
                mode, system = "bypassPermissions", system + "\n\n" + helpdoc.prompt(True)
            else:
                tools, mode = ["--tools", "", "--strict-mcp-config"], "default"
                system = rules.HINT + "\n\n" + helpdoc.prompt(False)
        cmd = [str(CLAUDE), "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
               *tools, "--model", prefs.MODELS[self.model], *effort, "--permission-mode", mode,
               "--append-system-prompt", system] + (["--session-id", sid] if new else ["--resume", sid])
        env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}
        env["PULT_SID"] = sid       # по нему desk.py проверяет галочку этого чата
        env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = str(COMPACT_WINDOW)
        env["BASH_MAX_OUTPUT_LENGTH"] = str(BASH_OUTPUT)
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=cwd, env=env, creationflags=NO_WINDOW)
        self.busy, self.stopping, self.stage = False, False, ""
        self.pend, self.after = [], []      # pend — написано во время передачи дел; after — отправить после первого хода
        self.text, self.tools, self.answer, self.dirty = "", [], [], False
        self.used = time.time()
        self.turn, self.adds, self.ctx = 0, 0, 0
        self.roll_due = 0                   # когда проверить размер после ответа с дописанными сообщениями
        self.limit_reset = 0                # Claude отказал по лимиту: время сброса
        self.last_uuid = None
        self.err_tail = b""
        threading.Thread(target=self.read, daemon=True).start()
        threading.Thread(target=self.read_err, daemon=True).start()

    def alive(self):
        return self.p.poll() is None

    def write(self, obj):
        self.p.stdin.write((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        self.p.stdin.flush()

    def message(self, text, extra=""):
        content = [{"type": "text", "text": text}]
        if extra:
            content.append({"type": "text", "text": f"{rules.OPEN_TAG}\n{extra}\n{rules.CLOSE_TAG}"})
        self.write({"type": "user", "message": {"role": "user", "content": content}})
        self.used = time.time()

    def new_rules(self, text):
        """Темы, которых у процесса ещё нет: запоминаются за чатом и уходят вместе с этим сообщением."""
        project = (OWN["chats"].get(self.sid) or {}).get("project") or project_hint.get(self.sid, "")
        fresh = [t for t in rules.themes(project, self.cwd, text, self.sid) if t not in self.themes]
        if not fresh:
            return ""
        self.themes += fresh
        own_chat(self.sid)["themes"] = self.themes
        save_own()
        return rules.body(fresh)

    def begin(self):
        self.busy, self.stopping = True, False
        self.roll_due = 0
        self.text, self.tools, self.answer, self.dirty = "", [], [], True
        set_state(self.sid, "working")

    def say(self, text):
        extra = "" if text == HANDOFF_ASK else self.new_rules(text)
        self.turn += 1
        self.begin()
        self.message(text, extra)

    def add(self, text):
        """Сообщение, пока Claude ещё отвечает: он прочитает его по ходу."""
        extra = self.new_rules(text)
        self.turn += 1
        self.adds += 1
        self.message(text, extra)

    def read(self):
        for raw in self.p.stdout:
            try:
                j = json.loads(raw)
                if isinstance(j, dict):
                    with L:
                        self.event(j)
            except ValueError:
                continue
            except Exception as e:
                log(f"чат {self.sid[:8]}: {type(e).__name__}: {e}")
        self.p.wait()
        with L:
            self.gone()

    def event(self, j):
        t = j.get("type")
        if j.get("parent_tool_use_id") and t in ("stream_event", "assistant", "user"):
            return                          # пишет фоновый помощник, а не сам чат
        if t in ("stream_event", "assistant") and not self.busy:
            self.begin()                    # Claude сам начал ход (ответ помощника, расписание)
        if t == "stream_event":
            e = j.get("event") or {}
            if e.get("type") == "content_block_start" and (e.get("content_block") or {}).get("type") == "text":
                self.text, self.dirty = "", True
            elif e.get("type") == "content_block_delta" and (e.get("delta") or {}).get("type") == "text_delta":
                self.text += e["delta"].get("text", "")
                self.dirty = True
        elif t == "assistant":
            msg = j.get("message") or {}
            self.last_uuid = j.get("uuid") or self.last_uuid
            u = msg.get("usage") or {}
            if u:
                self.ctx = (u.get("input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)
            for part in msg.get("content") or []:
                if not isinstance(part, dict):
                    continue
                if part.get("type") == "text":
                    self.answer.append(part.get("text") or "")
                elif part.get("type") == "tool_use":
                    name = str(part.get("name") or "").split("__")[-1]
                    what = (part.get("input") or {}).get("description") or ""
                    self.tools = (self.tools + [f"{name}: {what}".strip(": ")[:160]])[-6:]
                    self.dirty = True
        elif t == "system" and j.get("subtype") == "compact_boundary":
            was = (j.get("compact_metadata") or {}).get("pre_tokens")
            self.tools = (self.tools + ["Сжал историю чата, продолжаю"])[-6:]
            self.dirty = True
            log(f"чат {self.sid[:8]}: сжатие по ходу ответа (было {was})")
        elif t == "result":
            self.result(j)
        elif t == "rate_limit_event":
            info = j.get("rate_limit_info") or {}
            limits_put(info)
            if info.get("status") == "rejected":
                self.limit_reset = info.get("resetsAt") or -1
            elif info.get("status"):
                self.limit_reset = 0

    def result(self, j):
        stopped, self.stopping = self.stopping, False
        failed = bool(j.get("is_error")) and not stopped
        adds, self.adds = self.adds, 0
        self.busy, self.used = False, time.time()
        self.text, self.tools, self.dirty = "", [], False
        emit({"type": "partial", "sid": self.sid, "text": "", "tools": []})
        note = str(j.get("result") or "Claude вернул ошибку.")[:300] if failed else ""
        if failed:
            log(f"чат {self.sid[:8]}: {note}")
        seen, self.limit_reset = self.limit_reset, 0
        if failed and (seen or LIMIT_TEXT.search(note)):
            at = reset_time(seen, note) + 60
            OWN["resume"][self.sid] = {"at": at, "cwd": self.cwd}
            save_own()
            when = time.strftime("%H:%M" if at - time.time() < 20 * 3600 else "%d.%m в %H:%M", time.localtime(at))
            note = f"Лимит Claude закончился. Продолжу сам в {when}."
            log(f"чат {self.sid[:8]}: {note}")
        if self.stage == "handoff":
            self.stage = ""
            move(self, "" if failed or stopped else "\n\n".join(self.answer).strip())
        else:
            set_state(self.sid, "error" if failed else "idle", note)
            if not stopped and not self.after:
                emit({"type": "done", "sid": self.sid, "ok": not failed, "text": (note if failed else "\n".join(self.answer).strip())[:600]})
            if self.after and not failed:
                text, self.after = "\n\n".join(self.after), []
                self.say(text)
            elif not failed and not stopped:
                if adds:                    # дописанное могло ещё не начаться — проверим чуть позже
                    self.roll_due = time.time() + ROLL_QUIET
                else:
                    self.maybe_roll()
        dispatch()

    def maybe_roll(self):
        on, limit = roll_settings()
        born = (OWN["chats"].get(self.sid) or {}).get("born") or 0
        if not on or self.ctx <= limit or time.time() - born < ROLL_PAUSE or self.sid in OWN["moved"] or not self.alive():
            return
        if foreign_owns(self.sid):
            return
        self.stage = "handoff"
        log(f"чат {self.sid[:8]} больше порога ({self.ctx} > {limit}) — прошу передачу дел")
        self.say(HANDOFF_ASK)

    def gone(self):
        mine = PROCS.get(self.sid) is self
        if mine:
            PROCS.pop(self.sid)
        if self.busy:
            self.busy = False
            lost = self.pend + self.after
            if self.stopping:
                set_state(self.sid, "idle")
            else:
                tail = self.err_tail.decode("utf-8", "ignore").strip()[-200:]
                note = "Claude остановился" + (": " + tail if tail else ".") + (" Не отправлено: " + " / ".join(lost)[:200] if lost else "")
                log(f"чат {self.sid[:8]}: {note}")
                set_state(self.sid, "error", note)
                emit({"type": "done", "sid": self.sid, "ok": False, "text": note[:600]})
            emit({"type": "partial", "sid": self.sid, "text": "", "tools": []})
        if mine:
            dispatch()

    def read_err(self):
        for raw in self.p.stderr:
            self.err_tail = (self.err_tail + raw)[-2000:]

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(timeout=20)
        except Exception:
            if self.alive():
                kill_tree(self.p.pid)


def retire(pr):
    if PROCS.get(pr.sid) is pr:
        PROCS.pop(pr.sid)
    threading.Thread(target=pr.close, daemon=True).start()


project_hint = {}           # проект чата, как его видит сервер (для выбора правил)


# ---------- переезд ----------
def move(pr, text):
    """Передача дел готова: новая сессия в той же цепочке. id чата и лента не меняются."""
    pend, pr.pend = pr.pend, []
    taken = foreign_owns(pr.sid)         # пока писали передачу дел, чат мог перевезти личный пульт
    if taken or len(text) < 200:
        log(f"чат {pr.sid[:8]}: " + ("его переносит личный пульт" if taken else "передача дел не получилась") + ", переезд отменён")
        set_state(pr.sid, "idle")
        if pend:
            pr.say("\n\n".join(pend))
        return
    new = str(uuid.uuid4())
    prev = OWN["chats"].get(pr.sid) or {}
    OWN["chats"][new] = {**{k: prev[k] for k in ("project", "name", "helper", "themes", "effort", *prefs.FLAGS, *prefs.LISTS) if k in prev},
                         "model": prefs_of(pr.sid)["model"], "born": time.time(), "from": pr.sid, "cwd": pr.cwd}   # модель — выбранная сейчас, а не та, с которой запущен процесс
    project_hint[new] = project_hint.get(pr.sid, "")
    try:
        npr = PROCS[new] = Proc(new, pr.cwd, True)
    except OSError as e:
        OWN["chats"].pop(new, None)
        log(f"чат {pr.sid[:8]}: новая сессия не запустилась ({e})")
        set_state(pr.sid, "error", "Переезд не получился, чат остался как есть.")
        return
    OWN["moved"][pr.sid] = {"to": new, "at": time.time()}
    save_own()
    npr.after = pend
    emit({"type": "moved", "old": pr.sid, "new": new})
    set_state(pr.sid, "idle")
    npr.say(f"{SEAM_CONT} — это тот же разговор, просто прошлый чат стал слишком большим. Пользователь НЕ должен заметить переезд: "
            f"не здоровайся, не подтверждай, не пересказывай передачу и не говори, что чат новый. Вот передача дел:\n\n{text}\n\n"
            "Если в передаче есть раздел «Расписание:» — сначала молча заново создай каждое задание оттуда через CronCreate (recurring: true, тот же cron и prompt).\n\n"
            + ("Следом придёт сообщение пользователя — пока просто ответь одним словом: ок" if pend else
               "Если в передаче есть дело, которое шло прямо сейчас и не закончено, — молча продолжай его. Иначе ответь ровно одним словом: ок"))
    log(f"чат переехал ({pr.sid[:8]} → {new[:8]})")
    if "Расписание:" in text:
        retire(pr)                  # иначе расписания сработают дважды


# ---------- очередь ----------
def running():
    return sum(1 for pr in PROCS.values() if pr.busy)


def room():
    """Освобождает место под новый процесс: закрывает самый давно простаивающий."""
    idle = sorted((x for x in PROCS.values() if not x.busy), key=lambda x: x.used)
    while len(PROCS) >= PROC_MAX and idle:
        retire(idle.pop(0))
    return len(PROCS) < PROC_MAX


def start(sid, cwd, new, texts):
    pr = PROCS.get(sid)
    if not pr or not pr.alive():
        if not room():
            return False
        pr = PROCS[sid] = Proc(sid, cwd, new)
    pr.say("\n\n".join(texts))
    return True


def dispatch():
    if stopping_runner.is_set():
        return
    while QUEUE and running() < RUN_MAX:
        job = QUEUE[0]
        try:
            refused = claim(job["sid"])
            if refused:
                QUEUE.pop(0)
                set_state(job["sid"], "error", "Не отправлено (чат занят в другом окне): " + " / ".join(job["texts"])[:200])
                continue
            if not start(job["sid"], job["cwd"], job["new"], job["texts"]):
                return
            QUEUE.pop(0)
        except OSError as e:
            QUEUE.pop(0)
            set_state(job["sid"], "error", f"Claude не запустился: {e}"[:300])


# ---------- команды ----------
def cmd_send(d):
    text, cid, new = str(d.get("text") or "").strip(), str(d.get("cid") or "")[:40], bool(d.get("new"))
    asked = str(d["sid"])
    if not text:
        return {"error": "Пустое сообщение."}
    now = time.time()
    for k in [k for k, v in SENT.items() if now - v[0] > SENT_KEEP]:
        SENT.pop(k)
    if cid and (asked, cid) in SENT:
        return {**SENT[(asked, cid)][1], "dup": True}
    sid = follow(asked)
    drop_resume(sid)
    known = OWN["chats"].get(sid) or {}
    cwd = str(d.get("cwd") or "") if sid == asked and d.get("cwd") else known.get("cwd", "")
    if not cwd or not Path(cwd).is_dir():
        return {"error": "Папка этого чата пропала."}
    project_hint[sid] = str(d.get("project") or project_hint.get(sid, ""))
    refused = claim(sid)
    if refused:
        return refused
    pr = PROCS.get(sid)
    if pr and (not pr.alive() or (not pr.busy and pr.last_uuid and last_uuid(sid) not in (None, pr.last_uuid))):
        retire(pr)                  # в чат писали из другого окна — этот процесс отстал, поднимем свежий
        pr = None
    if pr and not pr.busy and pr.prefs != prefs_of(sid):
        retire(pr)                  # сменили модель, усилие или галочки — Claude поднимется уже с ними
        pr = None
    if new:
        OWN["chats"][sid] = {"desk": True, "born": now, "cwd": cwd, **prefs.clean(d.get("prefs")),
                             **{k: str(d[k])[:90] for k in ("project", "name") if d.get(k)},
                             **({"helper": True} if d.get("helper") is True else {})}
        save_own()
    job = next((q for q in QUEUE if q["sid"] == sid), None)
    state = "working"
    if pr and pr.stage == "handoff":
        pr.pend.append(text)
    elif pr and pr.busy:
        pr.add(text)
    elif job:
        job["texts"].append(text)
        state = "queued"
    elif running() < RUN_MAX and start(sid, cwd, new, [text]):
        pass
    else:
        QUEUE.append({"sid": sid, "cwd": cwd, "new": new, "texts": [text]})
        set_state(sid, "queued")
        state = "queued"
    res = {"ok": True, "sid": sid, "state": state}
    if cid:
        SENT[(asked, cid)] = (now, res)
    return res


def cmd_stop(d):
    """Мягкое прерывание хода: процесс жив, следующее сообщение без холодного старта. Неотправленное возвращается в поле ввода."""
    sid = follow(str(d["sid"]))
    drop_resume(sid)
    for q in list(QUEUE):
        if q["sid"] == sid:
            QUEUE.remove(q)
            set_state(sid, "idle")
            return {"ok": True, "pend": "\n\n".join(q["texts"])}
    pr = PROCS.get(sid)
    if not pr or not pr.alive() or not pr.busy:
        f = foreign(sid)
        if f and f["lost"]:
            kill_tree(f["proc"].pid)
            log(f"чат {sid[:8]}: остановлен процесс, оставшийся без хозяина")
        elif f:
            return {"error": "Этот чат отвечает не здесь (старый пульт, VS Code или телефон) — останови его там."}
        set_state(sid, "idle")
        return {"ok": True, "pend": ""}
    pend, pr.pend, pr.after = "\n\n".join(pr.pend + pr.after), [], []
    pr.stopping = True
    turn = pr.turn
    try:
        pr.write({"type": "control_request", "request_id": uuid.uuid4().hex[:8], "request": {"subtype": "interrupt"}})
    except OSError:
        pass

    def guard():
        time.sleep(STOP_WAIT)
        with L:
            if pr.alive() and pr.busy and pr.turn == turn:      # только тот ход, который останавливали
                kill_tree(pr.p.pid)
    threading.Thread(target=guard, daemon=True).start()
    return {"ok": True, "pend": pend}


def cmd_prefs(d):
    """Настройки одного чата (sid) или общие (sid пустой). Вступают в силу со следующего сообщения."""
    new = prefs.clean(d.get("prefs"))
    if not new:
        return {"error": "Нечего менять."}
    sid = follow(str(d["sid"])) if d.get("sid") else ""
    (own_chat(sid) if sid else OWN["defaults"]).update(new)
    save_own()
    log(f"настройки {sid[:8] or 'общие'}: {new}")
    emit({"type": "prefs", "sid": sid})
    return {"ok": True}


def cmd_edit(d):
    """Имя, проект, закреп, архив — по id чата; поверх настроек старого пульта, сами они не меняются."""
    chat, f = str(d["chat"]), d.get("fields") or {}
    over = OWN["over"].setdefault(chat, {})
    for k, size in (("name", 90), ("project", 60)):
        if isinstance(f.get(k), str):
            over[k] = f[k].strip()[:size]
            if k == "name" and not over[k]:
                over.pop(k)
    for k in ("pin", "archive"):
        if isinstance(f.get(k), bool):
            over[k] = f[k]
    save_own()
    return {"ok": True}


def cmd_roll(d):
    """Переезд по кнопке: передача дел и свежая сессия в той же ленте."""
    sid = follow(str(d["sid"]))
    cwd = str(d.get("cwd") or "") or (OWN["chats"].get(sid) or {}).get("cwd", "")
    if not cwd or not Path(cwd).is_dir():
        return {"error": "Папка этого чата пропала."}
    refused = claim(sid)
    if refused:
        return refused
    pr = PROCS.get(sid)
    if (pr and pr.busy) or any(q["sid"] == sid for q in QUEUE):
        return {"error": "Чат сейчас отвечает — дождись конца."}
    if running() >= RUN_MAX:
        return {"error": "Сейчас отвечают другие чаты, попробуй позже."}
    project_hint[sid] = str(d.get("project") or project_hint.get(sid, ""))
    if pr and (not pr.alive() or pr.prefs != prefs_of(sid)):
        retire(pr)
        pr = None
    if not pr:
        if not room():
            return {"error": "Нет свободного места под процесс, попробуй позже."}
        pr = PROCS[sid] = Proc(sid, cwd, False)
    pr.stage = "handoff"
    pr.say(HANDOFF_ASK)
    return {"ok": True, "sid": sid}


def cmd_status(_):
    items = {s: dict(v) for s, v in STATES.items()}
    for sid, pr in PROCS.items():
        if pr.busy:
            items.setdefault(sid, {"state": "working", "note": ""}).update(text=pr.text, tools=pr.tools)
    return {"ok": True, "items": items}


def cmd_shutdown(d):
    busy = running() + len(QUEUE)
    if busy and not d.get("force"):
        return {"error": f"Идёт ответов: {busy}. Дождись или останови."}
    stopping_runner.set()
    return {"ok": True}


COMMANDS = {"send": cmd_send, "stop": cmd_stop, "prefs": cmd_prefs, "edit": cmd_edit, "roll": cmd_roll,
            "status": cmd_status, "shutdown": cmd_shutdown}


# ---------- связь ----------
def send_json(conn, obj):
    conn.send_bytes(json.dumps(obj, ensure_ascii=False).encode("utf-8"))


def serve_one(conn):
    try:
        d = json.loads(conn.recv_bytes(4 * 2**20))
        if d.get("cmd") == "watch":
            q = queue.Queue(maxsize=1000)
            with L:
                send_json(conn, {"type": "snapshot", **cmd_status(None)})
                WATCHERS.add(q)
            try:
                while q in WATCHERS and not stopping_runner.is_set():
                    try:
                        ev = q.get(timeout=10)
                    except queue.Empty:
                        ev = {"type": "ping"}
                    send_json(conn, ev)
            finally:
                WATCHERS.discard(q)
            return
        fn = COMMANDS.get(d.get("cmd"))
        try:
            if not fn:
                res = {"error": "нет такой команды"}
            else:
                with L:
                    res = fn(d)
        except Exception as e:
            log(f"{d.get('cmd')}: {type(e).__name__}: {e}")
            res = {"error": "не получилось: " + str(e)[:200]}
        send_json(conn, res)
        if stopping_runner.is_set():
            time.sleep(0.2)
            Client(PIPE, authkey=authkey()).close()      # разбудить accept, чтобы выйти
    except (EOFError, OSError, ValueError):
        pass
    finally:
        conn.close()


def ticker():
    last_gc = last_save = time.time()
    while not stopping_runner.is_set():
        time.sleep(0.12)
        with L:
            if own_dirty and time.time() - last_save > 5:
                last_save = time.time()
                save_own()                  # сервер сам заметит, что файл изменился
            for pr in PROCS.values():
                if pr.dirty and pr.busy:
                    pr.dirty = False
                    if pr.stage != "handoff":       # передачу дел пользователь не видит
                        emit({"type": "partial", "sid": pr.sid, "text": pr.text, "tools": pr.tools})
            for pr in list(PROCS.values()):
                if pr.roll_due and not pr.busy and time.time() >= pr.roll_due:
                    pr.roll_due = 0
                    try:
                        pr.maybe_roll()
                    except OSError as e:
                        log(f"чат {pr.sid[:8]}: переезд не начался ({e})")
            if time.time() - last_gc > 30:
                last_gc = time.time()
                for pr in list(PROCS.values()):
                    if not pr.busy and (not pr.alive() or time.time() - pr.used > IDLE_CLOSE):
                        retire(pr)
                resume_due()
                dispatch()


def main():
    try:
        listener = Listener(PIPE, authkey=authkey())
    except PermissionError:
        sys.exit("runner уже запущен")
    OWN.update(load_own())
    threading.Thread(target=ticker, daemon=True).start()
    log("запущен")
    while not stopping_runner.is_set():
        try:
            conn = listener.accept()
        except (OSError, EOFError, AuthenticationError) as e:
            log(f"отклонено подключение: {type(e).__name__}")
            time.sleep(0.1)
            continue
        threading.Thread(target=serve_one, args=(conn,), daemon=True).start()
    with L:
        procs = list(PROCS.values())
    for pr in procs:
        pr.close()
    with L:
        if own_dirty:
            save_own()
    log("остановлен")


if __name__ == "__main__":
    main()
