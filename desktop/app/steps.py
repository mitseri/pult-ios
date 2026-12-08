"""Мастер первого запуска: что уже готово на компьютере и как сделать следующий шаг.

Каждая проверка быстрая и без сети — окно вызывает их раз в пару секунд.
"""
import json
import os
import subprocess
from pathlib import Path

from paths import MAC, WIN, claude_path

INSTALL_WIN = "irm https://claude.ai/install.ps1 | iex"
INSTALL_MAC = "curl -fsSL https://claude.ai/install.sh | bash"
GUIDE = "https://pult-site.laau-site.workers.dev/guide"


# ---------- проверки ----------
def claude_installed():
    return claude_path().exists()


def claude_logged_in():
    """Вход в Claude: ключ API, файл входа или запись в связке ключей Mac."""
    if os.environ.get("ANTHROPIC_API_KEY"):
        return True
    home = Path.home()
    if (home / ".claude" / ".credentials.json").exists():
        return True
    try:
        if json.loads((home / ".claude.json").read_text(encoding="utf-8")).get("oauthAccount"):
            return True
    except (OSError, ValueError):
        pass
    if MAC:
        r = subprocess.run(["security", "find-generic-password", "-s", "Claude Code-credentials"],
                           capture_output=True)
        return r.returncode == 0
    return False


_cg = None


def _quartz():
    global _cg
    if _cg is None:
        import ctypes
        _cg = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
        for f in ("CGPreflightPostEventAccess", "CGRequestPostEventAccess",
                  "CGPreflightScreenCaptureAccess", "CGRequestScreenCaptureAccess"):
            if hasattr(_cg, f):
                getattr(_cg, f).restype = ctypes.c_bool
    return _cg


def mac_access():
    """(универсальный доступ, запись экрана) — только на Mac."""
    cg = _quartz()
    ax = cg.CGPreflightPostEventAccess() if hasattr(cg, "CGPreflightPostEventAccess") else True
    sc = cg.CGPreflightScreenCaptureAccess() if hasattr(cg, "CGPreflightScreenCaptureAccess") else True
    return bool(ax), bool(sc)


# ---------- действия ----------
def _terminal(command):
    """Открыть видимое окно терминала с командой — человек видит, что происходит."""
    if WIN:
        subprocess.Popen(["powershell", "-NoExit", "-NoProfile", "-Command", command],
                         creationflags=subprocess.CREATE_NEW_CONSOLE)
    else:
        script = command.replace("\\", "\\\\").replace('"', '\\"')
        subprocess.Popen(["osascript", "-e", f'tell application "Terminal" to do script "{script}"',
                          "-e", 'tell application "Terminal" to activate'])


def install_claude():
    _terminal(INSTALL_WIN if WIN else INSTALL_MAC)


def login_claude():
    p = claude_path()
    _terminal(f"& '{p}'" if WIN else f"'{p}'")


def open_url(url):
    if WIN:
        os.startfile(url)
    else:
        subprocess.Popen(["open", url])


def ask_mac_access():
    cg = _quartz()
    ax, sc = mac_access()
    if not ax:
        cg.CGRequestPostEventAccess()
        open_url("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    elif not sc:
        cg.CGRequestScreenCaptureAccess()
        open_url("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")


# ---------- список шагов ----------
def plan(devices, skipped_access=False):
    """Шаги по порядку: (ключ, заголовок, готово?, пояснение, кнопка, действие)."""
    inst = claude_installed()
    logged = inst and claude_logged_in()
    out = [
        ("install", "Установить Claude Code", inst,
         "Официальная программа Anthropic. Нажми кнопку — откроется окно, установка идёт сама 1–2 минуты.",
         "Установить", install_claude),
        ("login", "Войти в аккаунт Claude", logged,
         "Нужна подписка Claude Pro/Max или ключ API. Откроется окно Claude Code — выбери вход и подтверди в браузере.",
         "Войти", login_claude),
    ]
    if MAC:
        ax, sc = mac_access()
        out.append(("access", "Разрешить управление экраном", (ax and sc) or skipped_access,
                    ("Чтобы видеть экран и нажимать с телефона: Настройки → Конфиденциальность → "
                     + ("Универсальный доступ" if not ax else "Запись экрана")
                     + " → включи «Пульт». После записи экрана перезапусти программу."),
                    "Открыть настройки", ask_mac_access))
    out.append(("phone", "Подключить iPhone", bool(devices),
                "Открой «Пульт» на iPhone и наведи камеру на QR ниже или введи код.", None, None))
    return out
