"""Проверка обновлений: сайт отдаёт version.json, программа сравнивает со своей версией.

Windows — скачиваем установщик и ставим тихо (Inno сам закроет программу и запустит новую).
Mac — открываем скачивание dmg в браузере.
"""
import json
import os
import subprocess
import tempfile
import urllib.request
import webbrowser

from paths import MAC, WIN
from version import VERSION

URL = "https://pult-site.laau-site.workers.dev/version.json"


def _v(s):
    try:
        return tuple(int(x) for x in str(s).split("."))
    except ValueError:
        return (0,)


def check():
    """None — обновлений нет; иначе dict из version.json с полем url для этой системы."""
    req = urllib.request.Request(URL, headers={"User-Agent": f"Pult/{VERSION}"})
    with urllib.request.urlopen(req, timeout=10) as r:
        info = json.load(r)
    if _v(info.get("version")) <= _v(VERSION):
        return None
    if WIN:
        info["url"] = info.get("win")
    elif MAC:
        import platform
        info["url"] = info.get("mac_arm" if platform.machine() == "arm64" else "mac_intel")
    return info if info.get("url") else None


def install(info):
    """Windows: скачать и запустить установщик тихо. Возвращает True, если программу пора закрыть."""
    if not WIN:
        webbrowser.open(info["url"])
        return False
    path = os.path.join(tempfile.gettempdir(), "Pult-Setup.exe")
    req = urllib.request.Request(info["url"], headers={"User-Agent": f"Pult/{VERSION}"})
    with urllib.request.urlopen(req, timeout=120) as r, open(path, "wb") as f:
        while chunk := r.read(1 << 16):
            f.write(chunk)
    subprocess.Popen([path, "/SILENT", "/SUPPRESSMSGBOXES", "/NORESTART"], close_fds=True)
    return True
