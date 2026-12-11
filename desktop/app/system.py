"""«Система» с телефона: состояние компа, буфер обмена, открытые программы и уборка.

Уборка переносит только в Корзину и только то, что само нашлось при последнем поиске.
Программы не убиваются: им отправляется просьба закрыться, о несохранённом они спросят сами.
"""
import ctypes
import hashlib
import json
import os
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import psutil

import pcctl
from paths import WIN

if WIN:
    import ctypes.wintypes as W

NOWIN = pcctl.NOWIN
CLIP_MAX = 100_000


def _run(args, timeout=25, data=None):
    return subprocess.run(args, input=data, capture_output=True, timeout=timeout, creationflags=NOWIN,
                          **({} if data is not None else {"stdin": subprocess.DEVNULL}))


def _ps(cmd, data=None):
    return _run(["powershell", "-NoProfile", "-NonInteractive", "-Command", "[Console]::OutputEncoding=[Text.Encoding]::UTF8; " + cmd], data=data)


# ---------- состояние ----------
_disks = {"at": 0.0, "items": []}


def _physical():
    """Здоровье самих дисков. Опрос Windows медленный (секунды), поэтому раз в полчаса и в фоне: отдаём, что уже знаем."""
    if WIN and time.time() - _disks["at"] >= 1800:
        _disks["at"] = time.time()
        threading.Thread(target=_ask_disks, daemon=True).start()
    return _disks["items"]


def _ask_disks():
    try:
        out = _ps("Get-PhysicalDisk | Select FriendlyName,HealthStatus | ConvertTo-Json -Compress").stdout.decode("utf-8", "replace").strip()
        j = json.loads(out) if out else []
        _disks["items"] = [{"name": d.get("FriendlyName") or "диск", "ok": d.get("HealthStatus") == "Healthy"} for d in (j if isinstance(j, list) else [j])]
    except (OSError, ValueError, subprocess.SubprocessError):
        _disks["items"] = []


def _gpu():
    try:
        line = _run(["nvidia-smi", "--query-gpu=name,temperature.gpu,utilization.gpu", "--format=csv,noheader,nounits"], timeout=8).stdout.decode("utf-8", "replace").splitlines()[0]
        name, temp, load = [x.strip() for x in line.split(",")]
        return {"name": name, "temp": int(float(temp)), "load": int(float(load))}
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return None


def _health():
    drives, warns = [], []
    for part in psutil.disk_partitions(all=False):
        if "cdrom" in (part.opts or "") or not part.fstype or (not WIN and part.mountpoint != "/"):
            continue
        try:
            u = psutil.disk_usage(part.mountpoint)
        except OSError:
            continue
        name = part.mountpoint.rstrip("\\") or "/"
        drives.append({"name": name, "total": round(u.total / 2**30), "free": round(u.free / 2**30), "pct": round(u.percent)})
        if u.free < 20 * 2**30 or u.percent >= 92:
            warns.append(f"Диск {name}: свободно всего {u.free / 2**30:.0f} ГБ")
    for d in _physical():
        if not d["ok"]:
            warns.append(f"{d['name']}: Windows считает диск неисправным — сделай копию важного")
    vm = psutil.virtual_memory()
    if vm.percent >= 92:
        warns.append(f"Память почти вся занята: {vm.percent:.0f}%")
    gpu = _gpu()
    if gpu and gpu["temp"] >= 85:
        warns.append(f"Видеокарта горячая: {gpu['temp']} °C")
    bat = psutil.sensors_battery() if hasattr(psutil, "sensors_battery") else None
    return {"cpu": round(psutil.cpu_percent(0.3)), "ram": round(vm.percent), "ram_gb": round(vm.total / 2**30),
            "up_h": round((time.time() - psutil.boot_time()) / 3600), "drives": drives, "gpu": gpu,
            "battery": {"pct": round(bat.percent), "plugged": bool(bat.power_plugged)} if bat else None, "warns": warns}


# ---------- программы ----------
def _windows():
    """{pid: [окна]} — только то, что видно на панели задач."""
    u, dwm = ctypes.windll.user32, ctypes.windll.dwmapi
    found = {}

    @ctypes.WINFUNCTYPE(W.BOOL, W.HWND, W.LPARAM)
    def each(h, _):
        if not u.IsWindowVisible(h) or not u.GetWindowTextLengthW(h) or u.GetWindow(h, 4):
            return True
        if u.GetWindowLongW(h, -20) & 0x80:                 # служебные окна
            return True
        cloaked = ctypes.c_int(0)
        dwm.DwmGetWindowAttribute(W.HWND(h), 14, ctypes.byref(cloaked), 4)
        if cloaked.value:
            return True
        title = ctypes.create_unicode_buffer(200)
        u.GetWindowTextW(h, title, 200)
        pid = W.DWORD()
        u.GetWindowThreadProcessId(h, ctypes.byref(pid))
        found.setdefault(pid.value, []).append((h, title.value))
        return True

    u.EnumWindows(each, 0)
    found.pop(os.getpid(), None)
    return found


def _programs():
    if not WIN:
        return []
    out = []
    for pid, wins in _windows().items():
        try:
            p = psutil.Process(pid)
            name, mem = p.name(), p.memory_info().rss
        except psutil.Error:
            continue
        if name.lower() in ("explorer.exe", "textinputhost.exe"):
            continue
        out.append({"pid": pid, "name": name[:-4] if name.lower().endswith(".exe") else name, "title": wins[0][1], "mb": round(mem / 2**20)})
    return sorted(out, key=lambda x: -x["mb"])[:30]


def _heavy():
    """Что занимает память: процессы с одним именем складываются."""
    total = {}
    for p in psutil.process_iter(["name", "memory_info"]):
        n, m = p.info["name"], p.info["memory_info"]
        if n and m:
            total[n] = total.get(n, 0) + m.rss
    return [{"name": n, "mb": round(m / 2**20)} for n, m in sorted(total.items(), key=lambda x: -x[1])[:8]]


def info(_=None):
    return {**_health(), "programs": _programs(), "heavy": _heavy(), "windows": WIN}


# ---------- буфер обмена ----------
def _clip_get():
    r = _ps("Get-Clipboard -Raw") if WIN else _run(["pbpaste"])
    return r.stdout.decode("utf-8", "replace").rstrip("\r\n")[:CLIP_MAX]


def _clip_set(text):
    data = text.encode("utf-8")
    if WIN:
        r = _ps("Set-Clipboard -Value ([IO.StreamReader]::new([Console]::OpenStandardInput(),[Text.Encoding]::UTF8).ReadToEnd())", data=data)
    else:
        r = subprocess.run(["pbcopy"], input=data, env={**os.environ, "LANG": "en_US.UTF-8"}, capture_output=True, timeout=10)
    if r.returncode:
        raise ValueError("Комп не принял текст в буфер.")


# ---------- уборка ----------
_junk = {"items": [], "running": False, "at": 0.0}
_junk_lock = threading.Lock()


def _size(p, limit_s=5):
    if p.is_file():
        return p.stat().st_size
    t0, total = time.time(), 0
    for root, _, names in os.walk(p):
        for f in names:
            try:
                total += os.path.getsize(os.path.join(root, f))
            except OSError:
                pass
        if time.time() - t0 > limit_s:
            break
    return total


def _digest(p):
    h = hashlib.sha1()
    with open(p, "rb") as f:
        while chunk := f.read(2**20):
            h.update(chunk)
    return h.hexdigest()


def _scan():
    items, now = [], time.time()

    def add(cat, p, size, why):
        items.append({"id": hashlib.sha1(str(p).encode("utf-8", "surrogatepass")).hexdigest()[:12], "cat": cat, "name": p.name, "path": str(p),
                      "mb": round(size / 2**20, 1), "why": why})

    try:
        tmp = Path(tempfile.gettempdir())
        for p in tmp.iterdir():
            try:
                days = int((now - p.stat().st_mtime) // 86400)
                if days < 7 or p.name.startswith("_MEI") or "claude" in p.name.lower():
                    continue
                size = _size(p)
            except OSError:
                continue
            if size > 2**20:
                add("Временные файлы", p, size, f"не менялись {days} дн.")
        local = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "Library" / "Caches")
        for cat, p in (("Кэш программ", local / "pip" / "cache"), ("Кэш программ", local / "npm-cache" / "_cacache")):
            if p.is_dir():
                size = _size(p, 20)
                if size > 200 * 2**20:
                    add(cat, p, size, "скачается заново, если понадобится")
        by_size = {}
        dl = Path.home() / "Downloads"
        for p in dl.iterdir() if dl.is_dir() else []:
            try:
                if p.is_file() and 20 * 2**20 < p.stat().st_size < 4 * 2**30:
                    by_size.setdefault(p.stat().st_size, []).append(p)
            except OSError:
                pass
        for size, group in by_size.items():
            if len(group) < 2:
                continue
            seen = {}
            for p in sorted(group, key=lambda x: (len(x.name), x.name)):      # короткое имя считаем оригиналом
                try:
                    d = _digest(p)
                except OSError:
                    continue
                if d in seen:
                    add("Копии в «Загрузках»", p, size, f"то же самое, что «{seen[d]}»")
                else:
                    seen[d] = p.name
        items.sort(key=lambda x: (x["cat"], -x["mb"]))
        _junk.update(items=items[:150], at=time.time())
    finally:
        _junk["running"] = False


def junk(_=None):
    return {"running": _junk["running"], "at": _junk["at"],
            "items": [{k: x[k] for k in ("id", "cat", "name", "mb", "why")} for x in _junk["items"]]}


def _clean(ids):
    ids = set(ids or [])
    chosen = [x for x in _junk["items"] if x["id"] in ids]          # только из последнего поиска — чужие пути не принимаются
    if not chosen:
        raise ValueError("Ничего не выбрано.")
    gone, bad = set(), 0
    for x in chosen:
        try:
            pcctl._trash(Path(x["path"]))
            gone.add(x["id"])
        except (ValueError, OSError):
            bad += 1
    _junk["items"] = [x for x in _junk["items"] if x["id"] not in gone]
    pcctl.log(f"уборка: в корзину {len(gone)}, не вышло {bad}")
    return {"ok": True, "moved": len(gone), "bad": bad}


def act(d):
    a = d.get("a")
    if a == "clip_get":
        return {"ok": True, "text": _clip_get()}
    if a == "clip_set":
        text = str(d.get("text") or "")
        if not text or len(text) > CLIP_MAX:
            raise ValueError("Пустой или слишком длинный текст.")
        _clip_set(text)
        return {"ok": True}
    if a == "close":
        pid = d.get("pid")
        wins = _windows().get(pid) if WIN else None
        if not wins:
            raise ValueError("Этой программы уже нет.")
        for h, _ in wins:
            ctypes.windll.user32.PostMessageW(W.HWND(h), 0x0010, 0, 0)      # WM_CLOSE
        pcctl.log(f"программы: просьба закрыться, pid {pid}")
        return {"ok": True}
    if a == "scan":
        with _junk_lock:
            if not _junk["running"]:
                _junk["running"] = True
                threading.Thread(target=_scan, daemon=True).start()
        return {"ok": True}
    if a == "clean":
        return _clean(d.get("ids"))
    raise ValueError("Неизвестное действие.")
