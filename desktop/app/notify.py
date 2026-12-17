"""Уведомления: ответ готов или сорвался, а этот чат сейчас никто не смотрит.

Всплывашка Windows на компе (в Telegram не идёт) и событие окнам, чтобы пометить заголовок.
Только для ответов нового ядра — за ответы старого пульта уведомляет он сам, повторов нет.
"""
import base64
import urllib.parse
import json
import re
import subprocess
import threading
from pathlib import Path

import db
import indexer

HERE = Path(__file__).resolve().parent
from paths import DATA, WIN
CONF = DATA / "settings.json"
NO_WINDOW = 0x08000000 if WIN else 0
SERVICE = "[служебное от пульта"

views = {}          # id окна -> чат, который в нём открыт и перед глазами ("" — никакой)
_lock = threading.Lock()
log = print         # сервер подставляет свой журнал


def settings(_=None):
    try:
        d = json.loads(CONF.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        d = {}
    return {"toast": d.get("toast", True) is not False}


def save_settings(d):
    if not isinstance(d.get("toast"), bool):
        raise ValueError("плохой запрос")
    with _lock:
        tmp = CONF.with_suffix(".tmp")
        tmp.write_text(json.dumps({"toast": d["toast"]}), encoding="utf-8")
        tmp.replace(CONF)
    indexer.publish({"type": "settings", **settings()})
    return settings()


# ---------- кто что смотрит ----------
def view(d):
    wid, chat = str(d.get("w") or ""), str(d.get("chat") or "")
    if not re.fullmatch(r"[\w\-]{8,64}", wid) or (chat and not indexer.CHAT_ID.fullmatch(chat)):
        raise ValueError("плохой запрос")
    with _lock:
        if wid in views:            # только окна с живым потоком событий
            views[wid] = chat
    if chat:
        clear(chat)
    return {"ok": True}


def opened(wid):
    if re.fullmatch(r"[\w\-]{8,64}", wid or ""):
        with _lock:
            views[wid] = ""


def closed(wid):
    with _lock:
        views.pop(wid, None)


def watched(chat):
    with _lock:
        return chat in views.values()


# ---------- всплывашка ----------
# Кнопки ведут на pult:… (обработчик proto.py, регистрируется в HKCU). Tag = чат: новая всплывашка чата заменяет старую.
TOAST_PS = r"""
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$t = [Console]::In.ReadToEnd() | ConvertFrom-Json
$x = New-Object Windows.Data.Xml.Dom.XmlDocument
$x.LoadXml($t.xml)
$n = [Windows.UI.Notifications.ToastNotification]::new($x)
if ($t.tag) { $n.Tag = $t.tag; $n.Group = 'pult' }
$id = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($id).Show($n)
"""


CLEAR_PS = r"""
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
$id = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::History.Remove([Console]::In.ReadToEnd().Trim(), 'pult', $id)
"""
_shown = set()      # чаты, чья всплывашка ещё может висеть в центре уведомлений


def clear(chat):
    """Чат прочитан (в окне или на телефоне) — его всплывашку из центра уведомлений убираем."""
    tag = (chat or "")[:60]
    with _lock:
        if not WIN or tag not in _shown:
            return
        _shown.discard(tag)

    def run():
        try:
            enc = base64.b64encode(CLEAR_PS.encode("utf-16-le")).decode()
            subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", enc],
                           input=tag.encode("ascii", "ignore"), capture_output=True, timeout=30, creationflags=NO_WINDOW)
        except Exception as e:
            log(f"уведомление: не убрал: {type(e).__name__}: {e}")
    threading.Thread(target=run, daemon=True).start()


def _esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def toast_xml(title, body, chat="", vybor=False, quiet=False):
    q = urllib.parse.quote(chat or "")
    launch = f' activationType="protocol" launch="pult:open?c={q}"' if chat else ""
    acts = ""
    if chat:
        def btn(name, url):
            return f'<action content="{_esc(name)}" activationType="protocol" arguments="{_esc(url)}"/>'
        if vybor:
            acts = btn("Открыть выбор", f"pult:open?c={q}")
        else:
            acts = btn("Продолжай", f"pult:send?c={q}&t=go") + btn("Объясни", f"pult:send?c={q}&t=explain") + btn("Открыть", f"pult:open?c={q}")
        acts = f"<actions>{acts}</actions>"
    audio = '<audio silent="true"/>' if quiet else ""
    return (f'<toast{launch}><visual><binding template="ToastGeneric"><text>{_esc(title[:80])}</text><text>{_esc(body[:200])}</text>'
            f"</binding></visual>{acts}{audio}</toast>")


def toast(title, body, chat="", vybor=False, quiet=False):
    """Всплывашка на самом компе. Кнопок нет: главное — уведомление на телефоне."""
    def run():
        if not WIN:
            try:
                q = lambda t: '"' + str(t).replace("\\", "\\\\").replace('"', '\\"') + '"'
                subprocess.run(["osascript", "-e", f"display notification {q(body[:200])} with title {q(title[:80])}"],
                               capture_output=True, timeout=15)
            except Exception as e:
                log(f"уведомление: {e}")
            return
        try:
            enc = base64.b64encode(TOAST_PS.encode("utf-16-le")).decode()
            data = {"xml": toast_xml(title, body, "", vybor, quiet), "tag": (chat or "")[:60]}
            if chat:
                with _lock:
                    _shown.add(chat[:60])
            r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", enc],
                               input=json.dumps(data).encode("ascii"),   # \uXXXX: кодировка консоли не испортит русский
                               capture_output=True, timeout=30, creationflags=NO_WINDOW)
            if r.returncode:
                log(f"уведомление: powershell вернул {r.returncode}: {r.stderr[:200]!r}")
        except Exception as e:
            log(f"уведомление: {type(e).__name__}: {e}")
    threading.Thread(target=run, daemon=True).start()


def _chat_of(sid):
    con = db.connect()
    try:
        r = con.execute("SELECT c.id, c.title FROM sessions s JOIN chats c ON c.id=s.chat_id WHERE s.sid=?", (sid,)).fetchone()
        return (r["id"], r["title"]) if r else (sid, "")
    finally:
        con.close()


def done(ev):
    """Событие runner: ход закончен. ev: sid, ok, text."""
    text = str(ev.get("text") or "").strip()
    if ev.get("ok") and (not text or text.lower().strip(".!") in ("ок", "ok")):
        return
    try:
        chat, title = _chat_of(ev["sid"])
    except Exception as e:
        log(f"уведомление: {type(e).__name__}: {e}")
        chat, title = ev["sid"], ""
    if watched(chat):
        return
    indexer.publish({"type": "notice", "chat": chat, "ok": bool(ev.get("ok"))})
    if not settings()["toast"]:
        return
    if title.startswith(SERVICE):
        title = ""
    vybor = bool(re.search(r"```(choices|vybor)", text))
    head = ("Нужен твой выбор" if vybor else "Claude ответил" if ev.get("ok") else "Ответ сорвался") + (f": {title[:50]}" if title else "")
    body = re.sub(r"```(choices|vybor).*?```", " ", text, flags=re.S)
    body = re.sub(r"[*#`]+", "", body).replace("\n", " ").strip()[:180] or "Открой пульт."
    toast(head, body, chat=chat, vybor=vybor)
