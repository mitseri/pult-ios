"""«Отправить позже»: телефон ставит текст в чат на ЧЧ:ММ, ядро само отправляет его в это время (один раз)."""
import json
import os
import re
import threading
import time
import uuid

import auth

SCHED = auth.ROOT / "schedule.json"
sched_lock = threading.Lock()
log = print


def _load():
    try:
        v = json.loads(SCHED.read_text(encoding="utf-8"))
        return v if isinstance(v, list) else []
    except (OSError, ValueError):
        return []


def _save(items):
    tmp = SCHED.with_name(SCHED.name + ".tmp")
    tmp.write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, SCHED)


def later_get(q=None):
    chat = str((q or {}).get("chat") or "")
    items = [x for x in _load() if x.get("action") == "send" and x.get("on")]
    return {"items": [x for x in items if not chat or x.get("chat") == chat]}


def later_add(d):
    """Телефон: отправить текст в чат в ЧЧ:ММ (один раз). {chat, text, at, title}"""
    chat, text, at = str(d.get("chat") or "")[:80], str(d.get("text") or "").strip()[:4000], str(d.get("at") or "")
    if not chat or not text or not re.fullmatch(r"([01]\d|2[0-3]):[0-5]\d", at):
        raise ValueError("Нужны чат, текст и время ЧЧ:ММ.")
    with sched_lock:
        items = _load()
        if len(items) >= 40:
            raise ValueError("Слишком много задач в расписании.")
        x = {"id": uuid.uuid4().hex[:8], "at": at, "action": "send", "on": True, "once": True, "note": text[:120],
             "made": time.time(), "chat": chat, "text": text, "title": str(d.get("title") or "")[:80]}
        items.append(x)
        _save(items)
    return x


def later_del(d):
    with sched_lock:
        _save([x for x in _load() if x.get("id") != str(d.get("id") or "")])
    return {"ok": True}


def _due(x, now):
    """Пора: наступило ЧЧ:ММ после постановки (поставили на 08:00 в 23:00 — значит завтра утром)."""
    h, m = map(int, x["at"].split(":"))
    t = time.localtime(x.get("made") or now)
    target = time.mktime((t.tm_year, t.tm_mon, t.tm_mday, h, m, 0, 0, 0, -1))
    if target <= (x.get("made") or now):
        target += 86400
    return now >= target


def start(send):
    """send(chat, text) — отправка через actions.send. Проверка раз в 20 секунд."""
    def loop():
        while True:
            time.sleep(20)
            try:
                now = time.time()
                with sched_lock:
                    items = _load()
                    due = [x for x in items if x.get("on") and x.get("action") == "send" and _due(x, now)]
                    if due:
                        _save([x for x in items if x not in due])
                for x in due:
                    try:
                        send(x["chat"], x["text"])
                        log(f"отложенное отправлено в {x['chat'][:8]}")
                    except Exception as e:
                        log(f"отложенное не ушло: {type(e).__name__}: {e}")
            except Exception as e:
                log(f"расписание: {type(e).__name__}: {e}")
    threading.Thread(target=loop, daemon=True, name="later").start()
