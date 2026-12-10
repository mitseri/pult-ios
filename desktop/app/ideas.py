"""Идеи: записал на ходу — потом отдал в работу. Хранятся на компьютере."""
import json
import os
import threading
import time
import uuid

from paths import DATA

FILE = DATA / "ideas.json"
lock = threading.RLock()


def _load():
    try:
        v = json.loads(FILE.read_text(encoding="utf-8"))
        if not isinstance(v, list):
            raise ValueError
    except FileNotFoundError:
        v = []
    except ValueError:          # испорченный файл не затираем молча
        FILE.replace(FILE.with_name(f"{FILE.name}.bad{int(time.time())}"))
        v = []
    return v


def get(_=None):
    with lock:
        return {"items": _load()}


def save(d):
    op = d.get("op")
    text = str(d.get("text") or "").strip()[:4000]
    project = str(d.get("project") or "").strip()[:90]
    with lock:
        items = _load()
        if op == "add":
            if not text:
                raise ValueError("Идея пустая.")
            items.insert(0, {"id": uuid.uuid4().hex[:8], "text": text, "project": project, "at": time.time(), "done": False})
        else:
            x = next((i for i in items if i["id"] == d.get("id")), None)
            if not x:
                raise ValueError("Такой идеи уже нет.")
            if op == "edit":
                if not text:
                    raise ValueError("Идея пустая.")
                x.update(text=text, project=project)
            elif op == "done":
                x["done"] = bool(d.get("on"))
            elif op == "del":
                items.remove(x)
            else:
                raise ValueError("Такой команды нет.")
        tmp = FILE.with_name(FILE.name + ".tmp")
        tmp.write_text(json.dumps(items[:1000], ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, FILE)
        return {"items": items[:1000]}
