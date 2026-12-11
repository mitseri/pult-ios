"""Компьютер с телефона: файлы (переименовать, переместить, папка, в корзину, открыть) и питание.

Пути — только через files.dl_path (обычные папки, без ключей и паролей). Удаление — только в Корзину.
"""
import ctypes
import os
import threading
import re
import shutil
import subprocess
from pathlib import Path

import files
from paths import DATA, WIN

if WIN:
    import ctypes.wintypes as W

BAD_NAME = re.compile(r'[<>:"/\\|?*\x00-\x1f]|^\s|\s$|^\.+$|^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$', re.I)
NOWIN = 0x08000000 if WIN else 0
_mac_timer = {"t": None}
pending = {"off": False}


RUNNABLE = {".exe", ".bat", ".cmd", ".com", ".scr", ".msi", ".lnk", ".ps1", ".psm1", ".vbs", ".vbe", ".js", ".jse", ".wsf", ".wsh", ".hta", ".jar", ".reg", ".cpl", ".url", ".app", ".command", ".sh", ".py", ".pyw", ".dll", ".appref-ms"}


def log(msg):
    try:
        with open(DATA / "core.log", "a", encoding="utf-8") as f:
            f.write(__import__("time").strftime("%d.%m.%Y %H:%M:%S") + "  " + msg + chr(10))
    except OSError:
        pass


def _any(raw):
    """Файл или папка в разрешённых местах (сам корень трогать нельзя)."""
    try:
        p = files.dl_path(raw, want_dir=True)
    except ValueError:
        p = files.dl_path(raw)
    if any(p == r for _, r in files.dl_roots()):
        raise ValueError("Эту папку трогать нельзя.")
    return p


def _name(n):
    n = str(n or "").strip()
    if not n or len(n) > 200 or BAD_NAME.search(n) or files.DL_DENY.search(n):
        raise ValueError("Такое имя нельзя.")
    return n


def ls(q):
    return files.files_list({"dir": q.get("dir", "")})


class SHFILEOPSTRUCTW(ctypes.Structure if WIN else object):
    _fields_ = [("hwnd", W.HWND), ("wFunc", W.UINT), ("pFrom", W.LPCWSTR), ("pTo", W.LPCWSTR), ("fFlags", ctypes.c_uint16),
                ("fAnyOperationsAborted", W.BOOL), ("hNameMappings", ctypes.c_void_p), ("lpszProgressTitle", W.LPCWSTR)] if WIN else []


def _osa(script):
    r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=30)
    if r.returncode:
        raise ValueError("macOS не дала это сделать: " + (r.stderr or "").strip()[:120])


def _q(t):
    return '"' + str(t).replace("\\", "\\\\").replace('"', '\\"') + '"'


def _trash(p):
    if not WIN:
        _osa(f"tell application \"Finder\" to delete (POSIX file {_q(p)} as alias)")
        return
    op = SHFILEOPSTRUCTW(None, 3, str(p) + "\0", None, 0x0040 | 0x0010 | 0x0400 | 0x0004, 0, None, None)  # DELETE, ALLOWUNDO|NOCONFIRM|NOERRORUI|SILENT
    if ctypes.windll.shell32.SHFileOperationW(ctypes.byref(op)) or op.fAnyOperationsAborted:
        raise ValueError("Не получилось убрать в корзину.")


def act(d):
    a = d.get("a")
    if a == "rename":
        p = _any(d.get("p"))
        t = p.with_name(_name(d.get("name")))
        if t.exists():
            raise ValueError("Такое имя уже есть.")
        p.rename(t)
        log(f"файлы: переименовано {p.name} → {t.name}")
        return {"ok": True, "path": str(t)}
    if a == "move":
        p = _any(d.get("p"))
        dst = files.dl_path(d.get("to"), want_dir=True)
        if p.is_dir() and (dst == p or p in dst.parents):
            raise ValueError("Папку нельзя переместить в саму себя.")
        t = dst / p.name
        if t.exists():
            raise ValueError("Там уже есть файл с таким именем.")
        os.replace(p, t) if p.drive == t.drive else shutil.move(str(p), str(t))
        log(f"файлы: перемещено {p.name} → {dst}")
        return {"ok": True, "path": str(t)}
    if a == "put":                          # файл, только что присланный с телефона, — в выбранную папку
        import actions
        src = Path(str(d.get("p") or "")).resolve()
        if src.parent not in (actions.PHOTOS.resolve(), actions.inbox().resolve()) or not src.is_file():
            raise ValueError("Файл не найден, загрузи заново.")
        dst = files.dl_path(d.get("to"), want_dir=True)
        name = Path(_name(d.get("name")))
        t = dst / name.name
        for i in range(2, 100):
            if not t.exists():
                break
            t = dst / f"{name.stem} ({i}){name.suffix}"
        if t.exists():
            raise ValueError("Там уже есть файл с таким именем.")
        shutil.move(str(src), str(t))
        log(f"файлы: с телефона {t.name} → {dst}")
        return {"ok": True, "path": str(t)}
    if a == "mkdir":
        dst = files.dl_path(d.get("to"), want_dir=True)
        t = dst / _name(d.get("name"))
        if t.parent != dst:
            raise ValueError("Такое имя нельзя.")
        if t.exists():
            raise ValueError("Такая папка уже есть.")
        t.mkdir()
        return {"ok": True, "path": str(t)}
    if a == "trash":
        p = _any(d.get("p"))
        _trash(p)
        log(f"файлы: в корзину {p.name}")
        return {"ok": True}
    if a == "open":
        p = _any(d.get("p"))
        if p.suffix.lower() in RUNNABLE:
            raise ValueError("Запускать программы и скрипты нельзя, только открывать документы.")
        os.startfile(str(p)) if WIN else subprocess.Popen(["open", str(p)])
        return {"ok": True}
    raise ValueError("Неизвестное действие.")


def _mac_power(d, a):
    if a == "lock":
        subprocess.run(["pmset", "displaysleepnow"], check=False)
    elif a == "sleep":
        subprocess.run(["pmset", "sleepnow"], check=False)
    elif a in ("off", "restart"):
        if _mac_timer["t"]:
            raise ValueError("Выключение уже запланировано — сначала отмени его.")
        sec = max(10, min(600, int(d.get("sec") or 60)))
        cmd = "shut down" if a == "off" else "restart"
        t = threading.Timer(sec, lambda: _osa(f"tell application \"System Events\" to {cmd}"))
        t.daemon = True
        t.start()
        _mac_timer["t"] = t
        pending["off"] = True
    elif a == "cancel":
        if _mac_timer["t"]:
            _mac_timer["t"].cancel()
            _mac_timer["t"] = None
        pending["off"] = False
    elif a == "mute":
        _osa("set volume output muted (not (output muted of (get volume settings)))")
    elif a in ("vol+", "vol-"):
        sign = "+" if a == "vol+" else "-"
        _osa(f"set volume output volume ((output volume of (get volume settings)) {sign} 10)")
    elif a in ("play", "next", "prev"):
        raise ValueError("Управление музыкой на Mac пока не поддерживается.")
    else:
        raise ValueError("Неизвестное действие.")
    log(f"питание: {a}")
    return {"ok": True, "pending": pending["off"]}


def power(d):
    a = d.get("a")
    if not WIN:
        return _mac_power(d, a)
    if a == "lock":
        ctypes.windll.user32.LockWorkStation()
    elif a == "sleep":
        subprocess.Popen(["rundll32.exe", "powrprof.dll,SetSuspendState", "0,1,0"], creationflags=NOWIN)
    elif a in ("off", "restart"):
        sec = max(10, min(600, int(d.get("sec") or 60)))
        r = subprocess.run(["shutdown", "/s" if a == "off" else "/r", "/t", str(sec), "/c", "Пульт: компьютер " +
                        ("выключится" if a == "off" else "перезагрузится") + " — отмена в приложении"], creationflags=NOWIN, check=False)
        if r.returncode == 1190:
            raise ValueError("Выключение уже запланировано — сначала отмени его.")
        if r.returncode != 0:
            raise ValueError(f"Windows не дала выключить (код {r.returncode}).")
        pending["off"] = True
    elif a == "cancel":
        r = subprocess.run(["shutdown", "/a"], creationflags=NOWIN, check=False)
        if r.returncode not in (0, 1116):  # 1116 — выключение и не было запланировано
            raise ValueError(f"Отменить не вышло (код {r.returncode}). Выключение ещё идёт!")
        pending["off"] = False
    elif a == "mute":
        _vk(0xAD)
    elif a in ("vol+", "vol-"):
        for _ in range(5):
            _vk(0xAF if a == "vol+" else 0xAE)
    elif a in ("play", "next", "prev"):
        _vk({"play": 0xB3, "next": 0xB0, "prev": 0xB1}[a])
    else:
        raise ValueError("Неизвестное действие.")
    log(f"питание: {a}")
    return {"ok": True, "pending": pending["off"]}


def _vk(vk):
    u = ctypes.windll.user32
    u.keybd_event(vk, 0, 0, 0)
    u.keybd_event(vk, 0, 2, 0)
