"""Экран компа: кадры JPEG и управление мышью и клавиатурой (Windows и Mac).

Предохранители: управление включается явно, само гаснет после 15 минут без действий
или если окно перестало брать кадры (закрыто, свёрнуто), зажатая кнопка отпускается без вестей от окна.
Окно присылает коды клавиш Windows (vk); на Mac они переводятся в коды Mac, «ctrl» становится Command.
"""
import ctypes
import io
import os
import subprocess
import tempfile
import threading
import time

from PIL import Image, ImageGrab

from paths import MAC, WIN

CTRL_TTL = 15 * 60
FRAME_GONE = 6          # столько секунд нет кадров — управление выключается
HOLD_GRACE = 4          # столько секунд нет вестей — кнопка мыши отпускается
TEXT_MAX = 1500
BUTTONS = ("left", "right", "middle")
MODS = {"ctrl": 0x11, "alt": 0x12, "shift": 0x10, "win": 0x5B}

lock = threading.RLock()
ctrl = {"until": 0.0, "frame": 0.0, "last": 0.0, "held": "", "x": 0.0, "y": 0.0}
log = print             # сервер подставляет свой журнал


# ======================= Windows =======================
if WIN:
    import ctypes.wintypes as W

    M_MOVE, M_LD, M_LU, M_RD, M_RU, M_MD, M_MU, M_WHEEL, M_HWHEEL, M_ABS, M_DESK = (
        0x1, 0x2, 0x4, 0x8, 0x10, 0x20, 0x40, 0x800, 0x1000, 0x8000, 0x4000)
    BTN = {"left": (M_LD, M_LU), "right": (M_RD, M_RU), "middle": (M_MD, M_MU)}
    KEY_EXT, KEY_UP, KEY_UNICODE = 0x1, 0x2, 0x4
    EXTENDED = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B, 0x5C, 0x6F, 0xA3, 0xA5}

    class MouseInput(ctypes.Structure):
        _fields_ = [("dx", ctypes.c_long), ("dy", ctypes.c_long), ("data", ctypes.c_ulong), ("flags", ctypes.c_ulong),
                    ("time", ctypes.c_ulong), ("extra", ctypes.c_size_t)]

    class KeyInput(ctypes.Structure):
        _fields_ = [("vk", ctypes.c_ushort), ("scan", ctypes.c_ushort), ("flags", ctypes.c_ulong),
                    ("time", ctypes.c_ulong), ("extra", ctypes.c_size_t)]

    class _Union(ctypes.Union):
        _fields_ = [("mi", MouseInput), ("ki", KeyInput)]

    class Input(ctypes.Structure):
        _anonymous_ = ("u",)
        _fields_ = [("type", ctypes.c_ulong), ("u", _Union)]

    class MonInfo(ctypes.Structure):
        _fields_ = [("cb", W.DWORD), ("rc", W.RECT), ("work", W.RECT), ("flags", W.DWORD), ("name", W.WCHAR * 32)]

    MONPROC = ctypes.WINFUNCTYPE(W.BOOL, W.HMONITOR, W.HDC, ctypes.POINTER(W.RECT), W.LPARAM)
    u32 = ctypes.WinDLL("user32")
    u32.SendInput.argtypes = [ctypes.c_uint, ctypes.POINTER(Input), ctypes.c_int]
    u32.SendInput.restype = ctypes.c_uint
    u32.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
    u32.SetThreadDpiAwarenessContext.restype = ctypes.c_void_p
    u32.GetMonitorInfoW.argtypes = [W.HMONITOR, ctypes.POINTER(MonInfo)]
    u32.EnumDisplayMonitors.argtypes = [W.HDC, ctypes.c_void_p, MONPROC, W.LPARAM]

    def monitors():
        """Мониторы в настоящих пикселях (основной первый) и весь виртуальный стол."""
        u32.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
        out = []

        def cb(h, dc, r, data):
            m = MonInfo()
            m.cb = ctypes.sizeof(MonInfo)
            u32.GetMonitorInfoW(h, ctypes.byref(m))
            out.append({"x": m.rc.left, "y": m.rc.top, "w": m.rc.right - m.rc.left, "h": m.rc.bottom - m.rc.top,
                        "main": bool(m.flags & 1)})
            return True

        u32.EnumDisplayMonitors(None, None, MONPROC(cb), 0)
        vx, vy, vw, vh = (u32.GetSystemMetrics(i) for i in (76, 77, 78, 79))
        out.sort(key=lambda m: (not m["main"], m["x"]))
        for n, m in enumerate(out, 1):
            m["n"] = n
        return out, (vx, vy, vw, vh)

    def grab(n):
        mons, (vx, vy, vw, vh) = monitors()
        r = mons[n - 1] if 1 <= n <= len(mons) else {"x": vx, "y": vy, "w": vw, "h": vh}
        try:
            img = ImageGrab.grab(all_screens=True)
        except OSError:
            raise ValueError("Экран сейчас не снять: компьютер заблокирован или спит.")
        x, y = r["x"] - vx, r["y"] - vy
        return img.convert("RGB").crop((x, y, x + r["w"], y + r["h"]))

    def send(events):
        if not events:
            return
        arr = (Input * len(events))(*events)
        if u32.SendInput(len(events), arr, ctypes.sizeof(Input)) != len(events):
            raise ValueError("Windows не пропустил нажатие (экран заблокирован или окно администратора).")

    def _mouse(flags, px, py, data=0):
        _m, (vx, vy, vw, vh) = monitors()
        nx, ny = (px - vx) / max(1, vw - 1), (py - vy) / max(1, vh - 1)
        i = Input(type=0)
        i.mi = MouseInput(int(nx * 65535 + 0.5), int(ny * 65535 + 0.5), data & 0xFFFFFFFF, flags | M_ABS | M_DESK, 0, 0)
        send([i])

    def move(px, py):
        _mouse(M_MOVE, px, py)

    def button(btn, down, px, py):
        _mouse(M_MOVE | BTN[btn][0 if down else 1], px, py)

    def wheel(px, py, dy, dx):
        if dy:
            _mouse(M_MOVE | M_WHEEL, px, py, max(-1200, min(1200, -dy)))
        if dx:
            _mouse(M_MOVE | M_HWHEEL, px, py, max(-1200, min(1200, dx)))

    def key_event(vk, scan, flags):
        i = Input(type=1)
        i.ki = KeyInput(vk, scan, flags, 0, 0)
        return i

    def press(vk, up):
        send([key_event(vk, u32.MapVirtualKeyW(vk, 0), (KEY_EXT if vk in EXTENDED else 0) | (KEY_UP if up else 0))])

    def type_text(text):
        """Символы идут как Unicode, поэтому раскладка компа не важна."""
        out = []
        data = text.replace("\r\n", "\n").encode("utf-16-le", "surrogatepass")
        for unit in (int.from_bytes(data[i:i + 2], "little") for i in range(0, len(data), 2)):
            if unit == 10:
                out += [key_event(0x0D, 0x1C, 0), key_event(0x0D, 0x1C, KEY_UP)]
            else:
                out += [key_event(0, unit, KEY_UNICODE), key_event(0, unit, KEY_UNICODE | KEY_UP)]
        send(out)

    def char_key(ch, mods):
        """Буква как клавиша: горячие клавиши игр (T, /, E) читаются по скан-коду."""
        r = u32.VkKeyScanW(ord(ch))
        if r == -1 or (r & 0xFF) == 0xFF or (r >> 8) & 6:
            return None, mods
        if (r >> 8) & 1 and "shift" not in mods:
            mods = mods + ["shift"]
        return r & 0xFF, mods

# ======================= Mac =======================
elif MAC:
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")

    class CGPoint(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

    class CGSize(ctypes.Structure):
        _fields_ = [("w", ctypes.c_double), ("h", ctypes.c_double)]

    class CGRect(ctypes.Structure):
        _fields_ = [("o", CGPoint), ("s", CGSize)]

    U32, P = ctypes.c_uint32, ctypes.c_void_p
    cg.CGMainDisplayID.restype = U32
    cg.CGGetActiveDisplayList.argtypes = [U32, ctypes.POINTER(U32), ctypes.POINTER(U32)]
    cg.CGDisplayBounds.argtypes = [U32]
    cg.CGDisplayBounds.restype = CGRect
    cg.CGEventCreateMouseEvent.argtypes = [P, U32, CGPoint, U32]
    cg.CGEventCreateMouseEvent.restype = P
    cg.CGEventCreateKeyboardEvent.argtypes = [P, ctypes.c_uint16, ctypes.c_bool]
    cg.CGEventCreateKeyboardEvent.restype = P
    cg.CGEventCreateScrollWheelEvent2.argtypes = [P, U32, U32, ctypes.c_int32, ctypes.c_int32, ctypes.c_int32]
    cg.CGEventCreateScrollWheelEvent2.restype = P
    cg.CGEventKeyboardSetUnicodeString.argtypes = [P, ctypes.c_ulong, ctypes.POINTER(ctypes.c_uint16)]
    cg.CGEventSetFlags.argtypes = [P, ctypes.c_uint64]
    cg.CGEventPost.argtypes = [U32, P]
    cf.CFRelease.argtypes = [P]
    for _f in ("CGPreflightPostEventAccess", "CGRequestPostEventAccess",
               "CGPreflightScreenCaptureAccess", "CGRequestScreenCaptureAccess"):
        if hasattr(cg, _f):
            getattr(cg, _f).restype = ctypes.c_bool

    # vk Windows -> код клавиши Mac
    VK_MAC = {0x08: 51, 0x09: 48, 0x0D: 36, 0x10: 56, 0x11: 55, 0x12: 58, 0x14: 57, 0x1B: 53, 0x20: 49,
              0x21: 116, 0x22: 121, 0x23: 119, 0x24: 115, 0x25: 123, 0x26: 126, 0x27: 124, 0x28: 125,
              0x2D: 114, 0x2E: 117, 0x5B: 59, 0x5C: 59, 0xA0: 56, 0xA1: 60, 0xA2: 55, 0xA3: 54, 0xA4: 58, 0xA5: 61,
              0xBA: 41, 0xBB: 24, 0xBC: 43, 0xBD: 27, 0xBE: 47, 0xBF: 44, 0xC0: 50, 0xDB: 33, 0xDC: 42, 0xDD: 30,
              0xDE: 39}
    VK_MAC.update(zip(range(0x30, 0x3A), (29, 18, 19, 20, 21, 23, 22, 26, 28, 25)))
    VK_MAC.update(zip(range(0x41, 0x5B), (0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17,
                                          32, 9, 13, 7, 16, 6)))
    VK_MAC.update(zip(range(0x70, 0x7C), (122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111)))
    FLAG = {55: 0x100000, 54: 0x100000, 56: 0x20000, 60: 0x20000, 59: 0x40000, 62: 0x40000, 58: 0x80000, 61: 0x80000}
    mac_mods = set()        # зажатые модификаторы (коды Mac)

    def _need_input():
        if hasattr(cg, "CGPreflightPostEventAccess") and not cg.CGPreflightPostEventAccess():
            cg.CGRequestPostEventAccess()
            raise ValueError("Mac не даёт управлять: Системные настройки → Конфиденциальность и безопасность → "
                             "Универсальный доступ → включи «Пульт».")

    def _post(ev, flags=None):
        if not ev:
            raise ValueError("Mac не создал событие.")
        try:
            if flags is not None:
                cg.CGEventSetFlags(ev, flags)
            cg.CGEventPost(0, ev)
        finally:
            cf.CFRelease(ev)

    def _displays():
        ids, cnt = (U32 * 16)(), U32(0)
        cg.CGGetActiveDisplayList(16, ids, ctypes.byref(cnt))
        return list(ids[:cnt.value]) or [cg.CGMainDisplayID()]

    def monitors():
        """Экраны в точках Mac (как у мыши); первый — основной, как у screencapture -D."""
        out = []
        for n, d in enumerate(_displays(), 1):
            b = cg.CGDisplayBounds(d)
            out.append({"n": n, "x": b.o.x, "y": b.o.y, "w": b.s.w, "h": b.s.h, "main": n == 1})
        return out, (0, 0, out[0]["w"], out[0]["h"])

    def grab(n):
        if hasattr(cg, "CGPreflightScreenCaptureAccess") and not cg.CGPreflightScreenCaptureAccess():
            cg.CGRequestScreenCaptureAccess()
            raise ValueError("Mac не даёт снять экран: Системные настройки → Конфиденциальность и безопасность → "
                             "Запись экрана → включи «Пульт» и перезапусти программу.")
        fd, path = tempfile.mkstemp(".jpg")
        os.close(fd)
        try:
            subprocess.run(["screencapture", "-x", "-t", "jpg", "-D", str(max(1, n)), path],
                           capture_output=True, timeout=20)
            img = Image.open(path)
            img.load()
            return img.convert("RGB")
        except (OSError, subprocess.SubprocessError):
            raise ValueError("Экран сейчас не снять: Mac заблокирован или спит.")
        finally:
            try:
                os.unlink(path)
            except OSError:
                pass

    MB = {"left": (0, 1, 2, 6), "right": (1, 3, 4, 7), "middle": (2, 25, 26, 27)}   # кнопка, нажать, отпустить, тянуть

    def move(px, py):
        _need_input()
        held = ctrl["held"]
        kind, b = (MB[held][3], MB[held][0]) if held else (5, 0)
        _post(cg.CGEventCreateMouseEvent(None, kind, CGPoint(px, py), b))

    def button(btn, down, px, py):
        _need_input()
        b = MB[btn]
        _post(cg.CGEventCreateMouseEvent(None, b[1] if down else b[2], CGPoint(px, py), b[0]))

    def wheel(px, py, dy, dx):
        _need_input()
        move(px, py)
        _post(cg.CGEventCreateScrollWheelEvent2(None, 0, 2, max(-1200, min(1200, -dy)), max(-1200, min(1200, -dx)), 0))

    def _flags():
        f = 0
        for k in mac_mods:
            f |= FLAG[k]
        return f

    def press(vk, up):
        _need_input()
        k = VK_MAC.get(vk)
        if k is None:
            raise ValueError("Этой клавиши на Mac нет.")
        if k in FLAG:
            (mac_mods.discard if up else mac_mods.add)(k)
        _post(cg.CGEventCreateKeyboardEvent(None, k, not up), _flags())

    def type_text(text):
        _need_input()
        lines = text.replace("\r\n", "\n").split("\n")
        for n, line in enumerate(lines):
            data = line.encode("utf-16-le", "surrogatepass")
            units = [int.from_bytes(data[i:i + 2], "little") for i in range(0, len(data), 2)]
            for i in range(0, len(units), 20):          # Mac берёт до 20 знаков за событие
                chunk = (ctypes.c_uint16 * len(units[i:i + 20]))(*units[i:i + 20])
                for down in (True, False):
                    ev = cg.CGEventCreateKeyboardEvent(None, 0, down)
                    cg.CGEventKeyboardSetUnicodeString(ev, len(chunk), chunk)
                    _post(ev, 0)
            if n < len(lines) - 1:
                _post(cg.CGEventCreateKeyboardEvent(None, 36, True), 0)
                _post(cg.CGEventCreateKeyboardEvent(None, 36, False), 0)

    def char_key(ch, mods):
        return None, mods

else:
    def monitors():
        raise ValueError("Экран доступен только на Windows и Mac.")

    grab = move = button = wheel = press = type_text = monitors

    def char_key(ch, mods):
        return None, mods


# ---------- экран ----------
def area(n):
    """Прямоугольник экрана n (0 = весь стол) в координатах мыши."""
    mons, (vx, vy, vw, vh) = monitors()
    if 1 <= n <= len(mons):
        m = mons[n - 1]
        return m["x"], m["y"], m["w"], m["h"]
    return vx, vy, vw, vh


def screens(_=None):
    mons, _v = monitors()
    return {"items": [{"n": m["n"], "w": int(m["w"]), "h": int(m["h"]), "main": m["main"]} for m in mons],
            "ctrl": state()}


def jpeg(q):
    try:
        n, width, quality = int(q.get("m", 1)), int(q.get("w", 1600)), int(q.get("q", 60))
    except ValueError:
        raise ValueError("плохой запрос")
    img = grab(n)
    width = min(2560, max(480, width))
    if img.width > width:
        img = img.resize((width, img.height * width // img.width), Image.BILINEAR)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=min(90, max(25, quality)))
    ctrl["frame"] = time.time()
    return buf.getvalue()


# ---------- управление ----------
def on():
    return time.time() < ctrl["until"]


def state():
    return {"on": on(), "left": max(0, int(ctrl["until"] - time.time()))}


def set_ctrl(d):
    with lock:
        if d.get("on") is True:
            was = on()
            ctrl["frame"] = ctrl["last"] = time.time()      # даём окну пару секунд на следующий кадр
            ctrl["until"] = time.time() + CTRL_TTL
            if not was:
                log("управление компом включено")
        else:
            off("выключено из окна")
    return state()


def off(reason):
    release_keys()
    release()
    if ctrl["until"]:
        ctrl["until"] = 0.0
        log(f"управление компом выключено ({reason})")


def need():
    if not on():
        raise ValueError("Сначала включи «Управление».")
    ctrl["until"] = ctrl["last"] = time.time()
    ctrl["until"] += CTRL_TTL


def release():
    btn = ctrl["held"]
    if btn:
        try:
            button(btn, False, ctrl["x"], ctrl["y"])
        except ValueError:
            pass            # экран заблокирован: отпускать уже нечего
        ctrl["held"] = ""


def mouse(d):
    a, x, y = d.get("a"), d.get("x"), d.get("y")
    for v in (x, y):
        if type(v) not in (int, float) or not 0 <= v <= 1:
            raise ValueError("Плохие координаты.")
    btn = d.get("b") or "left"
    if btn not in BUTTONS:
        raise ValueError("Неизвестная кнопка.")
    n = int(d.get("m") or 0)
    with lock:
        need()
        rx, ry, rw, rh = area(n)
        px, py = rx + x * (rw - 1), ry + y * (rh - 1)
        ctrl["x"], ctrl["y"] = px, py
        if a == "move":
            move(px, py)
        elif a == "down":
            release()
            move(px, py)
            button(btn, True, px, py)
            ctrl["held"] = btn
        elif a == "up":
            move(px, py)
            release()
        elif a == "click":
            release()
            move(px, py)
            time.sleep(0.03)            # страницы ждут наведения перед нажатием
            button(btn, True, px, py)
            time.sleep(0.03)
            button(btn, False, px, py)
        elif a == "wheel":
            move(px, py)
            wheel(px, py, int(d.get("dy") or 0), int(d.get("dx") or 0))
        else:
            raise ValueError("Неизвестное действие.")
    return state()


held_keys = {}          # зажатые из окна клавиши: код -> когда нажата или подтверждена
KEY_STUCK = 4           # без вестей из окна дольше — отпускаем сами


def raw_key(vk, up):
    """Режим «вся клавиатура»: нажатие и отпускание идут отдельно, поэтому работают любые сочетания."""
    if type(vk) is not int or not 0 < vk < 256:
        raise ValueError("Нечего нажимать.")
    with lock:
        need()
        press(vk, up)
        if up:
            held_keys.pop(vk, None)
        else:
            held_keys[vk] = time.time()
    return state()


def release_keys(older=0):
    for vk, at in list(held_keys.items()):
        if time.time() - at >= older:
            held_keys.pop(vk, None)
            try:
                press(vk, True)
            except ValueError:
                pass


def key(d):
    """Клавиша с модификаторами (vk) или один символ (ch)."""
    if d.get("a") in ("down", "up"):
        return raw_key(d.get("vk"), d["a"] == "up")
    vk, ch, mods = d.get("vk"), d.get("ch"), d.get("mods") or []
    if not isinstance(mods, list) or not all(isinstance(m, str) and m in MODS for m in mods):
        raise ValueError("Неизвестный модификатор.")
    with lock:
        need()
        if isinstance(ch, str) and len(ch) == 1 and ord(ch) < 128 and not set(mods) - {"shift"}:
            k, mods2 = char_key(ch, mods)
            if k:
                vk, ch, mods = k, None, mods2
        if isinstance(ch, str) and 0 < len(ch) <= 4 and not set(mods) - {"shift"}:
            type_text(ch)
        elif type(vk) is int and 0 < vk < 256:
            held = [MODS[m] for m in mods]
            pressed = []
            try:
                for k in held + [vk]:
                    press(k, False)
                    pressed.append(k)
                time.sleep(0.05)              # игре нужна пауза между нажатием и отпусканием
            finally:
                for k in reversed(pressed):
                    press(k, True)
        else:
            raise ValueError("Нечего нажимать.")
    return state()


def text(d):
    t = d.get("text")
    if not isinstance(t, str) or not 0 < len(t) <= TEXT_MAX:
        raise ValueError(f"Текст пустой или длиннее {TEXT_MAX} знаков.")
    with lock:
        need()
        type_text(t)
    log(f"введено {len(t)} симв.")
    return state()


def watch():
    while True:
        time.sleep(1)
        try:
            with lock:
                if ctrl["held"] and time.time() - ctrl["last"] > HOLD_GRACE:
                    release()
                if held_keys:
                    release_keys(older=KEY_STUCK)
                if ctrl["until"] and not on():
                    off("истекло время")
                elif on() and time.time() - ctrl["frame"] > FRAME_GONE:
                    off("окно экрана закрыто или свёрнуто")
        except Exception as e:
            log(f"экран: {type(e).__name__}: {e}")


def start():
    threading.Thread(target=watch, daemon=True, name="screen").start()
