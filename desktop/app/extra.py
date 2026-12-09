"""Фото и видео из переписки, голосовые, лимит Claude и загрузка компа."""
import json
import time
import sys
import os
import re
import shutil
import subprocess
import tempfile
import threading
from pathlib import Path

import indexer
from paths import DATA, WIN

LIMITS = DATA / "limits.json"            # пишет runner из ответов Claude
MEDIA = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".gif": "image/gif",
         ".mp4": "video/mp4", ".webm": "video/webm", ".mov": "video/quicktime"}
MEDIA_MAX = 300 * 2**20
log = print
PATH_RE = r'[A-Za-z]:[\\/][^<>|*?":\n\r]{1,300}' if WIN else r'/[^\n\r]{1,300}'


def _chat(v):
    v = str(v or "")
    if not indexer.CHAT_ID.fullmatch(v):
        raise ValueError("Нет такого чата.")
    return v


# ---------- фото и видео в ленте ----------
def media(con, q):
    """Отдаём только картинки и видео, путь к которым назван в этом чате."""
    chat, p = _chat(q.get("chat")), str(q.get("p") or "")
    ext = os.path.splitext(p)[1].lower()
    if ext not in MEDIA or not re.fullmatch(PATH_RE, p):
        raise ValueError("Это не картинка и не видео.")
    forms = {p, p.replace("\\", "\\\\"), p.replace("\\", "/")}
    if not any(con.execute("SELECT 1 FROM messages m JOIN sessions s ON s.sid=m.sid WHERE s.chat_id=? AND instr(m.text, ?)>0 LIMIT 1",
                           (chat, f)).fetchone() for f in forms):
        raise ValueError("Этого файла нет в переписке.")
    f = Path(p)
    try:
        size = f.stat().st_size
    except OSError:
        raise ValueError("Файла уже нет на компе.")
    if not f.is_file() or size > MEDIA_MAX:
        raise ValueError("Файл слишком большой.")
    return f, MEDIA[ext], size


# ---------- голос ----------
WHISPER = shutil.which("whisper") or ""      # если человек сам поставил openai-whisper
VOICE_MAX = 20 * 2**20
_voice = threading.Lock()


def voice(rfile, n, ctype):
    """Голосовое из окна: во временную папку, распознать на этом компе, сразу удалить."""
    if not 0 < n <= VOICE_MAX:
        raise ValueError("Запись пустая или слишком длинная.")
    data = rfile.read(n)
    if len(data) != n:
        raise ValueError("Связь оборвалась.")
    if not WHISPER:
        raise ValueError("Распознавание речи на компе не установлено.")
    if not _voice.acquire(timeout=5):
        raise ValueError("Ещё распознаю прошлое голосовое, подожди.")
    try:
        with tempfile.TemporaryDirectory(prefix="core2voice") as d:
            f = Path(d) / ("voice." + ("mp4" if "mp4" in ctype else "ogg" if "ogg" in ctype else "webm"))
            f.write_bytes(data)
            r = subprocess.run([WHISPER, str(f), "--model", "small", "--fp16", "False", "--output_format", "txt",
                                "--output_dir", d, "--verbose", "False"], stdin=subprocess.DEVNULL, capture_output=True, timeout=600,
                               env={**os.environ, "PYTHONIOENCODING": "utf-8"}, creationflags=0x08000000 if WIN else 0)
            out = Path(d) / "voice.txt"
            text = " ".join(out.read_text(encoding="utf-8").split()) if out.exists() else ""
            if not text and r.returncode:
                log("голос: " + r.stderr.decode("utf-8", "ignore")[-300:])
    except subprocess.TimeoutExpired:
        raise ValueError("Распознавание не уложилось в 10 минут.")
    finally:
        _voice.release()
    if not text:
        raise ValueError("Не разобрал, скажи ещё раз.")
    return {"text": text}


# ---------- лимит ----------
_live = {"at": 0.0, "d": None}


def _oauth_token():
    """Токен входа Claude Code: файл (Windows/Linux) или связка ключей macOS."""
    p = Path.home() / ".claude" / ".credentials.json"
    raw = None
    try:
        raw = p.read_text(encoding="utf-8")
    except OSError:
        if sys.platform == "darwin":
            try:
                raw = subprocess.run(["security", "find-generic-password", "-s", "Claude Code-credentials", "-w"],
                                     capture_output=True, text=True, timeout=5).stdout
            except (OSError, subprocess.SubprocessError):
                raw = None
    try:
        return json.loads(raw)["claudeAiOauth"]["accessToken"]
    except (TypeError, ValueError, KeyError):
        return None


def _live_limits():
    """Реальный лимит с сервера Anthropic — те же цифры, что в самом Claude. Не чаще раза в минуту."""
    now = time.time()
    if now - _live["at"] < 60:
        return _live["d"]
    _live["at"] = now
    tok = _oauth_token()
    if not tok:
        return _live["d"]
    try:
        import urllib.request
        from datetime import datetime
        req = urllib.request.Request("https://api.anthropic.com/api/oauth/usage", headers={
            "Authorization": "Bearer " + tok, "anthropic-beta": "oauth-2025-04-20", "User-Agent": "claude-code/2.0"})
        j = json.load(urllib.request.urlopen(req, timeout=10))
        out = {"at": now}
        for k in ("five_hour", "seven_day"):
            w = j.get(k) or {}
            if w.get("utilization") is not None:
                out[k] = {"used_percentage": round(float(w["utilization"])),
                          "resets_at": datetime.fromisoformat(w["resets_at"]).timestamp() if w.get("resets_at") else None}
        if len(out) > 1:
            _live["d"] = out
            try:
                LIMITS.write_text(json.dumps(out), encoding="utf-8")
            except OSError:
                pass
    except Exception:
        pass
    return _live["d"]


def limits(_=None):
    d = _live_limits()
    if not d:
        try:
            d = json.loads(LIMITS.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            d = {}
    d = dict(d)
    try:   # загрузка ПК — для полосы состояния в телефоне
        import psutil
        d["pc"] = {"cpu": round(psutil.cpu_percent(0.15)), "ram": round(psutil.virtual_memory().percent)}
    except Exception:
        pass
    return d
