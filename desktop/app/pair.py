"""Свои устройства ядра (devices.json, только отпечатки ключей). Телефоны привязываются через QR в link.py."""
import auth

log = print


def devices(_=None):
    return {"items": [{k: d.get(k) for k in ("id", "name", "at", "seen")} for d in auth.own_devices()]}


def delete(d):
    auth.del_device(str(d.get("id") or ""))
    return devices()
