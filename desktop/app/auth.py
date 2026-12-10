"""Вход в ядро программы: главный ключ (создаётся при первом запуске) и устройства, привязанные через QR.
Ключи не выводятся и не пишутся в журнал."""
import hashlib
import hmac
import json
import os
import threading
import time

from pathlib import Path
from paths import DATA, KEY_FILE, ensure_key

OWN_DEVICES = DATA / "devices.json"    # отпечатки устройств, не ключи
ROOT = DATA                            # папка выборов, настроек чатов, отметок прочитанного
_OWN_META = DATA / "meta.json"         # имена и настройки чатов
_OLD_META = Path.home() / ".claude" / "remote-control" / "desk_meta.json"   # рабочий пульт на этом ПК (только чтение)
_PERSONAL = Path.home() / ".claude" / "remote-control" / "core2"          # личный пульт на этом ПК (только чтение)
EXTERN_OWN = _PERSONAL / "own.json"    # чаты, которые он создал и переносил
META_FILE = next((p for p in (_OWN_META, _PERSONAL / "meta.json", _OLD_META) if p.exists()), _OWN_META)
ensure_key()


def load_meta():
    try:
        m = json.loads(META_FILE.read_text(encoding="utf-8"))
        return m if isinstance(m, dict) else {}
    except (OSError, ValueError):
        return {}


def host_ok(h, port):
    """Защита от подмены адреса (DNS rebinding): только локальные имена."""
    return (h or "").lower() in (f"127.0.0.1:{port}", f"localhost:{port}")


_key = {"mt": None, "k": ""}
_dev = {"mt": None, "hashes": []}


def main_key():
    try:
        mt = KEY_FILE.stat().st_mtime
        if mt != _key["mt"]:
            k = KEY_FILE.read_text(encoding="utf-8").strip()
            _key.update(mt=mt, k=k if len(k) >= 20 else "")      # короткий/пустой ключ = входа по нему нет
    except OSError:
        _key.update(mt=None, k="")
    return _key["k"]


_own_lock = threading.RLock()


def own_devices():
    try:
        items = json.loads(OWN_DEVICES.read_text(encoding="utf-8"))
        return [d for d in items if isinstance(d, dict) and d.get("hash")]
    except (OSError, ValueError, TypeError):
        return []


def _save_own(items):
    tmp = OWN_DEVICES.with_name(OWN_DEVICES.name + ".tmp")
    tmp.write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, OWN_DEVICES)


def add_device(d):
    with _own_lock:
        _save_own(own_devices() + [d])


def del_device(did):
    with _own_lock:
        _save_own([d for d in own_devices() if d.get("id") != did])


def _own_ok(h):
    """Своё устройство. Если в старом пульте отключили всё, что было при входе (например «отключить все»), отключается и оно."""
    with _own_lock:
        items = own_devices()
        for d in items:
            if not hmac.compare_digest(str(d["hash"]), h):
                continue
            if time.time() - d.get("seen", 0) > 600:
                d["seen"] = time.time()
                _save_own(items)
            return True
    return False


def device_ok(k):
    if not k:
        return False
    mk = main_key()
    if mk and hmac.compare_digest(k.encode(), mk.encode()):
        return True
    return _own_ok(hashlib.sha256(k.encode()).hexdigest())


def who(headers):
    """С какого устройства запрос — только имя для пометки в сообщении. Вход здесь не проверяется: это делает authed()."""
    k = headers.get("X-Desk-Key", "")
    agent = headers.get("User-Agent", "")
    kind = "iPhone" if "iPhone" in agent else "iPad" if "iPad" in agent else "Android" if "Android" in agent else ""
    if k:
        h = hashlib.sha256(k.encode()).hexdigest()
        for d in own_devices():
            if hmac.compare_digest(str(d.get("hash", "")), h):
                return str(d.get("name") or "без названия")
        mk = main_key()
        if mk and hmac.compare_digest(k.encode(), mk.encode()):
            local = (headers.get("Host") or "").lower().startswith(("127.0.0.1:", "localhost:"))
            return "Комп" if local else kind or "устройство с главным ключом"
    return ""


def authed(headers):
    return device_ok(headers.get("X-Desk-Key", ""))
