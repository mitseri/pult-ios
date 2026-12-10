"""Доска задач: к каждому чату свой список дел. Хранится на компьютере."""
import json
import os
import threading
import time
import uuid

from extra import _chat
from paths import DATA

BOARD = DATA / "board.json"
lock = threading.RLock()


def _load():
    try:
        b = json.loads(BOARD.read_text(encoding="utf-8"))
        if not isinstance(b, dict):
            raise ValueError
    except FileNotFoundError:
        b = {}
    except ValueError:          # испорченный файл не затираем молча
        BOARD.replace(BOARD.with_name(f"{BOARD.name}.bad{int(time.time())}"))
        b = {}
    b.setdefault("tasks", {})
    b.setdefault("show", [])
    return b


def get(_=None):
    with lock:
        return _load()


def save(d):
    op = d.get("op")
    chat = _chat(d.get("chat"))
    with lock:
        b = _load()
        items = b["tasks"].get(chat, [])
        if op == "add":
            text = str(d.get("text") or "").strip()[:2000]
            if not text:
                raise ValueError("Задача пустая.")
            items.append({"id": uuid.uuid4().hex[:8], "t": text, "done": False, "sent": 0})
        elif op in ("done", "del", "sent"):
            t = next((x for x in items if x["id"] == d.get("id")), None)
            if not t:
                raise ValueError("Такой задачи уже нет.")
            if op == "del":
                items.remove(t)
            elif op == "done":
                t["done"] = bool(d.get("on"))
            else:
                t["sent"] = time.time()
        elif op in ("pin", "unpin"):
            b["show"] = [x for x in b["show"] if x != chat]
            if op == "pin":
                b["show"] = (b["show"] + [chat])[-40:]
            else:               # убрали карточку — убираем и её список
                items = []
        else:
            raise ValueError("Такой команды нет.")
        if items:
            b["tasks"][chat] = items
        else:
            b["tasks"].pop(chat, None)
        tmp = BOARD.with_name(BOARD.name + ".tmp")
        tmp.write_text(json.dumps(b, ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, BOARD)
        return b
