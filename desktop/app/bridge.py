"""Связь сервера с runner.py: команды, поток событий, запуск runner, если его нет."""
import json
import subprocess
import sys
import threading
import time
from multiprocessing import AuthenticationError
from multiprocessing.connection import Client
from pathlib import Path

import indexer
import notify
import runner

HERE = Path(__file__).resolve().parent
# отдельный процесс без окна, не умирает вместе с сервером
DETACHED = 0x00000200 | 0x08000000
WIN = sys.platform == "win32"

items = {}                  # id сессии -> {"state", "note", "text", "tools"} — что идёт прямо сейчас
seen = {}                   # id сессии -> когда от неё в последний раз что-то приходило (для сторожа «чат завис»)
_lock = threading.Lock()


def _connect():
    return Client(runner.PIPE, authkey=runner.authkey())


def running():
    try:
        _connect().close()
        return True
    except (OSError, EOFError, AuthenticationError, RuntimeError):
        return False


def ensure():
    with _lock:
        if running():
            return
        cmd = [sys.executable, "--runner"] if getattr(sys, "frozen", False) else [sys.executable, str(HERE / "runner.py")]
        subprocess.Popen(cmd, cwd=HERE, creationflags=DETACHED if WIN else 0, start_new_session=not WIN, close_fds=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            time.sleep(0.1)
            if running():
                return
        raise RuntimeError("runner не запустился")


def call(cmd, start=True, **data):
    if start:
        ensure()
    c = _connect()
    try:
        runner.send_json(c, {"cmd": cmd, **data})
        if not c.poll(60):
            raise RuntimeError("runner не ответил")
        return json.loads(c.recv_bytes())
    finally:
        c.close()


def snapshot():
    return {"items": dict(items)}


def _apply(ev):
    t = ev.get("type")
    if t == "snapshot":
        for sid in [s for s in items if s not in ev["items"]]:
            indexer.set_run(sid, "idle", "")
        items.clear()
        items.update(ev["items"])
        for sid in items:
            seen[sid] = time.time()
        for sid, v in items.items():
            indexer.set_run(sid, v["state"], v.get("note", ""))
        indexer.publish({"type": "snapshot", **snapshot()})
        return
    if t in ("run", "partial"):
        seen[ev["sid"]] = time.time()
    if t == "run":
        if ev["state"] == "idle":
            items.pop(ev["sid"], None)
        else:
            items[ev["sid"]] = {"state": ev["state"], "note": ev["note"]}
        indexer.set_run(ev["sid"], ev["state"], ev["note"])
    elif t == "partial":
        if ev["sid"] in items:
            items[ev["sid"]].update(text=ev["text"], tools=ev["tools"])
        indexer.nudge()             # блок ответа только что мог лечь в журнал
    elif t == "moved":
        indexer.nudge()
    elif t == "done":
        indexer.nudge()
        notify.done(ev)
        return
    elif t == "ping":
        return
    indexer.publish(ev)


def _watch():
    while True:
        try:
            c = _connect()
            try:
                runner.send_json(c, {"cmd": "watch"})
                while c.poll(30):
                    _apply(json.loads(c.recv_bytes()))
            finally:
                c.close()
        except (OSError, EOFError, ValueError, AuthenticationError, RuntimeError):
            pass
        if items:                   # runner пропал — «работает» больше не показываем
            _apply({"type": "snapshot", "items": {}})
        time.sleep(1)


def start():
    threading.Thread(target=_watch, daemon=True, name="bridge").start()
