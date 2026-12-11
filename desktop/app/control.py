"""«Контроль»: помощник на компьютере сам напоминает и предупреждает — напоминания, зависшие чаты,
лимит Claude, место и память компьютера, утренняя сводка. Всё считается здесь и бесплатно; Claude зовётся,
только если человек написал для сводки свои правила."""
import json
import os
import shutil
import subprocess
import threading
import time
import uuid
from pathlib import Path

import extra
import indexer
import notify
from paths import DATA, claude_path

FILE = DATA / "control.json"
HANG = 30 * 60          # чат «работает» и молчит дольше — похоже, завис
LOW_DISK = 10           # ГБ
HIGH_RAM = 92           # %
FEED = 30
lock = threading.Lock()
log = print
_ram_high = 0
_chats = list           # даёт список чатов; ставит start()

DEFAULT = {"stuck": True, "pc": True, "summary": True, "summary_at": 540, "rules": "", "reminders": [], "feed": [], "mem": {}}


def _load():
    try:
        v = json.loads(FILE.read_text(encoding="utf-8"))
        if not isinstance(v, dict):
            v = {}
    except (OSError, ValueError):
        v = {}
    return {k: v.get(k, json.loads(json.dumps(d))) for k, d in DEFAULT.items()}


def _save(s):
    tmp = FILE.with_name(FILE.name + ".tmp")
    tmp.write_text(json.dumps(s, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, FILE)


def _public(s):
    return {k: s[k] for k in DEFAULT if k != "mem"}


def _minutes(t):
    x = time.localtime(t)
    return x.tm_hour * 60 + x.tm_min


def _day(t):
    return time.strftime("%Y-%m-%d", time.localtime(t))


def _next(at, repeat, now):
    """Следующий раз для повтора: те же часы и минуты, даже через переход на зимнее время."""
    step = 7 if repeat == "week" else 1
    x = time.localtime(at)
    n = 0
    while at <= now:
        n += step
        at = time.mktime((x.tm_year, x.tm_mon, x.tm_mday + n, x.tm_hour, x.tm_min, 0, 0, 0, -1))
    return at


def get(_=None):
    with lock:
        return _public(_load())


def post(d):
    a = d.get("a")
    if a == "now":
        threading.Thread(target=send_summary, daemon=True).start()
        return get()
    with lock:
        s = _load()
        if a == "set":
            for k in ("stuck", "pc", "summary"):
                if isinstance(d.get(k), bool):
                    s[k] = d[k]
            at = d.get("summary_at")
            if isinstance(at, int) and 0 <= at < 1440 and at != s["summary_at"]:
                s["summary_at"] = at
                now = time.time()
                # время на сегодня уже прошло — первая сводка завтра, а не прямо сейчас
                s["mem"]["summary_day"] = _day(now) if _minutes(now) >= at else ""
            if isinstance(d.get("rules"), str):
                s["rules"] = d["rules"].strip()[:2000]
        elif a == "add":
            text, at, repeat = str(d.get("text") or "").strip()[:300], d.get("at"), str(d.get("repeat") or "")
            if not text or not isinstance(at, (int, float)) or repeat not in ("", "day", "week"):
                raise ValueError("Нужны текст и время.")
            if not repeat and at < time.time() - 60:
                raise ValueError("Это время уже прошло.")
            if len(s["reminders"]) >= 50:
                raise ValueError("Слишком много напоминаний — удалите старые.")
            if repeat:
                at = _next(at, repeat, time.time() - 60)
            s["reminders"].append({"id": uuid.uuid4().hex[:8], "text": text, "at": float(at), "repeat": repeat})
            s["reminders"].sort(key=lambda r: r["at"])
        elif a == "del":
            s["reminders"] = [r for r in s["reminders"] if r["id"] != str(d.get("id") or "")]
        else:
            raise ValueError("плохой запрос")
        _save(s)
        return _public(s)


def say(title, text, chat="", short=""):
    """Записать в ленту, показать на компе и отправить на телефон (это делает link.py)."""
    with lock:
        s = _load()
        s["feed"] = ([{"at": time.time(), "title": title, "text": text, "chat": chat}] + s["feed"])[:FEED]
        _save(s)
    notify.toast(title, short or text, chat)
    indexer.publish({"type": "control", "title": title, "text": short or text, "chat": chat})


def _free_gb():
    return shutil.disk_usage(Path.home()).free / 2 ** 30


def _limits():
    try:
        d = extra.limits()
    except Exception:
        return []
    out = []
    for key, name in (("five_hour", "5 часов"), ("seven_day", "неделю")):
        w = d.get(key) or {}
        if isinstance(w.get("used_percentage"), (int, float)):
            out.append((key, name, round(w["used_percentage"]), w.get("resets_at")))
    return out


def _alive(c):
    return not c.get("archive")


def summary_text(reminders):
    now = time.time()
    chats = [c for c in _chats() if _alive(c)]
    recent = [c for c in chats if (c.get("last_at") or 0) > now - 86400]
    waiting = [c for c in chats if c.get("state") == "waiting_user" and (c.get("last_at") or 0) > now - 3 * 86400]
    errors = [c for c in recent if c.get("state") == "error"]
    names = lambda items: ", ".join("«" + (c.get("title") or "Чат")[:40] + "»" for c in items[:4]) + ("…" if len(items) > 4 else "")
    lines = [f"За сутки работали чаты: {len(recent)}" + (f" — {names(recent)}" if recent else "")]
    lines.append(f"Ждут тебя: {len(waiting)}" + (f" — {names(waiting)}" if waiting else ""))
    if errors:
        lines.append(f"С ошибкой: {len(errors)} — {names(errors)}")
    today = [r for r in reminders if _day(r["at"]) == _day(now)]
    if today:
        lines.append("Напоминания на сегодня: " + "; ".join(time.strftime("%H:%M ", time.localtime(r["at"])) + r["text"] for r in today[:6]))
    lim = _limits()
    if lim:
        lines.append("Лимит Claude: " + ", ".join(f"за {name} потрачено {pct}%" for _, name, pct, _r in lim))
    lines.append(f"Свободно на диске: {_free_gb():.0f} ГБ")
    short = f"Ждут тебя: {len(waiting)}. За сутки работали: {len(recent)}." + (f" Ошибок: {len(errors)}." if errors else "")
    return "\n".join(lines), short


def _by_rules(facts, rules):
    """Пересказать сводку по правилам человека. Не вышло — останется обычная."""
    prompt = ("Составь короткую утреннюю сводку для человека. Бери только факты ниже, ничего не выдумывай. "
              "Без вступлений и разметки, не длиннее 900 знаков.\n\nЕго правила для сводки:\n" + rules + "\n\nФакты:\n" + facts)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}
    try:
        r = subprocess.run([str(claude_path()), "-p", "--model", "claude-haiku-5-5", "--tools", "", "--strict-mcp-config",
                            "--no-session-persistence"], input=prompt.encode("utf-8"), capture_output=True, timeout=120,
                           env=env, cwd=str(DATA), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        text = r.stdout.decode("utf-8", "replace").strip()
        if r.returncode == 0 and text:
            return text[:1500]
        log(f"сводка по правилам не вышла: код {r.returncode}")
    except (OSError, subprocess.TimeoutExpired) as e:
        log(f"сводка по правилам не вышла: {type(e).__name__}")
    return ""


def send_summary():
    try:
        with lock:
            s = _load()
        text, short = summary_text(s["reminders"])
        if s["rules"]:
            own = _by_rules(text, s["rules"])
            if own:
                text, short = own, own[:180]
        say("Сводка", text, short=short)
    except Exception as e:
        log(f"сводка: {type(e).__name__}: {e}")


def tick(now=None):
    """Одна проверка. Что пора сказать — собираем под замком, говорим после."""
    global _ram_high
    now = now or time.time()
    out = []
    with lock:
        s = _load()
    chats = _chats() if s["stuck"] else []
    limits = _limits() if s["stuck"] else []
    free = _free_gb() if s["pc"] else None
    ram = None
    if s["pc"]:
        try:
            import psutil
            ram = psutil.virtual_memory().percent
        except Exception:
            pass
    summary = False
    with lock:
        s = _load()
        mem = s["mem"]
        keep = []
        for r in s["reminders"]:
            if r["at"] > now:
                keep.append(r)
                continue
            out.append(("Напоминание", r["text"], ""))
            if r["repeat"]:
                keep.append({**r, "at": _next(r["at"], r["repeat"], now)})
        s["reminders"] = sorted(keep, key=lambda r: r["at"])

        if s["stuck"]:
            seen = mem.get("hang") or {}
            hung = {}
            for c in chats:
                last = c.get("last_at") or 0
                if _alive(c) and c.get("state") == "working" and HANG < now - last < 86400:
                    hung[c["id"]] = last
                    if seen.get(c["id"]) != last:
                        out.append(("Чат, похоже, завис", f"«{(c.get('title') or 'Чат')[:60]}» молчит уже {int((now - last) // 60)} мин.", c["id"]))
            mem["hang"] = hung
            for key, name, pct, reset in limits:
                mark = str(reset or _day(now))[:16]
                if pct >= 90 and mem.get("lim_" + key) != mark:
                    mem["lim_" + key] = mark
                    out.append(("Лимит Claude кончается", f"За {name} потрачено уже {pct}%.", ""))

        if s["pc"]:
            if free is not None and free < LOW_DISK and now - mem.get("disk", 0) > 86400:
                mem["disk"] = now
                out.append(("Мало места на компьютере", f"Свободно всего {free:.1f} ГБ.", ""))
            _ram_high = _ram_high + 1 if ram is not None and ram >= HIGH_RAM else 0
            if _ram_high >= 5 and now - mem.get("ram", 0) > 6 * 3600:
                mem["ram"] = now
                out.append(("Компьютеру не хватает памяти", f"Занято {ram:.0f}% — чаты могут тормозить. Закрой лишние программы.", ""))

        late = _minutes(now) - s["summary_at"]
        if s["summary"] and 0 <= late < 240 and mem.get("summary_day") != _day(now):
            mem["summary_day"] = _day(now)
            summary = True
        _save(s)
    for title, text, chat in out:
        say(title, text, chat)
    if summary:
        send_summary()


def start(chats):
    """chats() — список чатов из базы. Проверка раз в 30 секунд."""
    global _chats
    _chats = chats

    def loop():
        time.sleep(45)                  # пусть индекс дочитает чаты
        while True:
            try:
                tick()
            except Exception as e:
                log(f"контроль: {type(e).__name__}: {e}")
            time.sleep(30)
    threading.Thread(target=loop, daemon=True, name="control").start()
