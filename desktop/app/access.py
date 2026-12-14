"""Подтверждение на компьютере для опасных действий с телефона: окно «Разрешить / Запретить».
Разрешение действует 10 минут на один вид действий. Нет ответа за минуту или ошибка окна — запрет."""
import subprocess
import sys
import threading
import time

from paths import DATA

TTL = 600
WAIT = 45                       # меньше, чем телефон ждёт ответ: ошибка успевает дойти
_grants = {}
_lock = threading.Lock()
WIN = sys.platform == "win32"
log = print
# Галочка в окне программы: мышь и клавиатура без вопроса. Ставится только на самом компьютере.
FREE_SCREEN = DATA / "screen_free"


def free_screen(on=None):
    if on is True:
        FREE_SCREEN.write_text("1")
    elif on is False:
        FREE_SCREEN.unlink(missing_ok=True)
    return FREE_SCREEN.exists()


def _ask(text):
    try:
        if WIN:
            import ctypes
            # MB_YESNO | MB_ICONQUESTION | MB_TOPMOST | MB_SETFOREGROUND | MB_DEFBUTTON2
            r = ctypes.windll.user32.MessageBoxTimeoutW(0, text, "Пульт: разрешить?", 0x4 | 0x20 | 0x40000 | 0x10000 | 0x100, 0, WAIT * 1000)
            return r == 6
        if sys.platform == "darwin":
            s = text.replace("\\", "\\\\").replace('"', '\\"')
            r = subprocess.run(["osascript", "-e", f'display dialog "{s}" buttons {{"Запретить","Разрешить"}} default button "Запретить" giving up after {WAIT}'],
                               capture_output=True, text=True, timeout=WAIT + 10)
            return "button returned:Разрешить" in r.stdout
    except Exception as e:
        log(f"доступ: окно не открылось: {type(e).__name__}")
    return False


def confirm(kind, text):
    """True — можно. Окно показывается только при первом обращении за 10 минут."""
    if kind == "screen" and free_screen():
        return True
    with _lock:
        if _grants.get(kind, 0) > time.time():
            return True
        ok = _ask(text + f"\n\nРазрешить на {TTL // 60} минут?")
        log(f"доступ: {kind} — {'разрешено' if ok else 'запрещено'}")
        if ok:
            _grants[kind] = time.time() + TTL
        return ok
