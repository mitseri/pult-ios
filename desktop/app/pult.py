"""«Пульт» для компа: ядро + связь с телефоном + маленькое окно (QR, автозапуск, телефоны).

  pult            — запустить (окно с QR); второй запуск просто показывает окно
  pult --hidden   — запуск при входе в систему, без окна
  pult --runner   — служебный процесс, который ведёт чаты Claude (запускает само ядро)
"""
import asyncio
import os
import socket
import sys
import threading
import time
from pathlib import Path

if getattr(sys, "frozen", False) and len(sys.argv) > 1 and sys.argv[1] == "--runner":
    import runner
    runner.main()
    sys.exit(0)

from paths import DATA, MAC, PORT, WIN, claude_path  # noqa: E402

if sys.stdout is None:                      # окно без консоли: печать — в файл
    _lf = DATA / "pult.log"
    if _lf.exists() and _lf.stat().st_size > 1_000_000:
        _lf.unlink()
    sys.stdout = sys.stderr = open(_lf, "a", encoding="utf-8", buffering=1)

SHOW_PORT = PORT + 2                         # второй запуск стучится сюда, чтобы показать окно
APP_ID = "ua.pultclaude.desktop"
FIRST = DATA / "autostart_asked"           # автозапуск включаем сами только в первый раз


# ---------- один экземпляр ----------
def already_running():
    try:
        with socket.create_connection(("127.0.0.1", SHOW_PORT), timeout=1) as s:
            s.sendall(b"show")
        return True
    except OSError:
        return False


def listen_show(cb):
    srv = socket.socket()
    srv.bind(("127.0.0.1", SHOW_PORT))
    srv.listen(2)

    def loop():
        while True:
            c, _ = srv.accept()
            with c:
                if c.recv(8) == b"show":
                    cb()
    threading.Thread(target=loop, daemon=True, name="show").start()


# ---------- автозапуск ----------
def launch_cmd():
    if getattr(sys, "frozen", False):
        return [sys.executable, "--hidden"]
    exe = Path(sys.executable)
    if WIN and (exe.parent / "pythonw.exe").exists():
        exe = exe.parent / "pythonw.exe"
    return [str(exe), str(Path(__file__).resolve()), "--hidden"]


PLIST = Path.home() / "Library" / "LaunchAgents" / f"{APP_ID}.plist"


def autostart_get():
    if WIN:
        import winreg
        try:
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Run") as k:
                winreg.QueryValueEx(k, "Pult")
            return True
        except OSError:
            return False
    return MAC and PLIST.exists()


def autostart_set(on):
    if WIN:
        import subprocess
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Run", 0,
                            winreg.KEY_SET_VALUE) as k:
            if on:
                winreg.SetValueEx(k, "Pult", 0, winreg.REG_SZ, subprocess.list2cmdline(launch_cmd()))
            else:
                try:
                    winreg.DeleteValue(k, "Pult")
                except OSError:
                    pass
    elif MAC:
        if on:
            from xml.sax.saxutils import escape
            args = "".join(f"<string>{escape(a)}</string>" for a in launch_cmd())
            PLIST.parent.mkdir(parents=True, exist_ok=True)
            PLIST.write_text(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                f'<plist version="1.0"><dict><key>Label</key><string>{APP_ID}</string>'
                f'<key>ProgramArguments</key><array>{args}</array><key>RunAtLoad</key><true/></dict></plist>\n',
                encoding="utf-8")
        else:
            PLIST.unlink(missing_ok=True)


# ---------- ядро и связь ----------
def start_core():
    import server
    threading.Thread(target=server.main, daemon=True, name="core").start()


def start_link():
    import link

    def run():
        while True:
            try:
                asyncio.run(link.Link().run())
            except Exception as e:
                print("связь:", type(e).__name__, e, flush=True)
            time.sleep(5)
    threading.Thread(target=run, daemon=True, name="link").start()


# ---------- окно ----------
BG, FG, MUTED, LINE, ACCENT = "#ffffff", "#1d1d1f", "#6e6e73", "#e5e5ea", "#0a84ff"


class Window:
    def __init__(self, hidden):
        import tkinter as tk
        from tkinter import font
        import link
        self.tk, self.link = tk, link
        self.root = r = tk.Tk()
        r.title("Пульт")
        r.configure(bg=BG)
        r.resizable(False, False)
        base = font.nametofont("TkDefaultFont").actual("family")
        self.f = {"h": (base, 17, "bold"), "t": (base, 12), "s": (base, 11), "code": ("Menlo" if MAC else "Consolas", 22, "bold")}
        r.protocol("WM_DELETE_WINDOW", self.hide)
        if MAC:
            r.createcommand("tk::mac::ReopenApplication", self.show)

        pad = {"padx": 24}
        tk.Label(r, text="Пульт ИИ-чатов", font=self.f["h"], bg=BG, fg=FG).pack(anchor="w", pady=(20, 2), **pad)
        self.status = tk.Label(r, text="", font=self.f["s"], bg=BG, fg=MUTED, justify="left", wraplength=330)
        self.status.pack(anchor="w", **pad)

        tk.Frame(r, height=1, bg=LINE).pack(fill="x", pady=14, **pad)
        tk.Label(r, text="Отсканируй камерой iPhone или введи код\nв приложении «Пульт»:", font=self.f["t"],
                 bg=BG, fg=FG, justify="left").pack(anchor="w", **pad)
        self.qr = tk.Label(r, bg=BG)
        self.qr.pack(pady=(10, 0))
        tk.Button(r, text="Новый код", font=self.f["t"], command=self.new_qr, relief="flat", bg="#f2f2f7", fg=FG,
                  activebackground=LINE, padx=14, pady=4, borderwidth=0).pack(pady=(6, 0))

        tk.Frame(r, height=1, bg=LINE).pack(fill="x", pady=14, **pad)
        self.auto = tk.BooleanVar(value=autostart_get())
        tk.Checkbutton(r, text="Запускать при входе в систему", variable=self.auto, command=self.toggle_auto,
                       font=self.f["t"], bg=BG, fg=FG, activebackground=BG, selectcolor=BG,
                       highlightthickness=0).pack(anchor="w", **pad)
        tk.Label(r, text="Телефоны", font=self.f["t"], bg=BG, fg=MUTED).pack(anchor="w", pady=(12, 4), **pad)
        self.phones = tk.Frame(r, bg=BG)
        self.phones.pack(fill="x", **pad)
        tk.Button(r, text="Выключить программу", font=self.f["s"], command=self.quit, relief="flat", bg=BG,
                  fg=MUTED, activebackground=BG, borderwidth=0).pack(pady=(14, 16))

        self.new_qr()
        self.refresh()
        if not FIRST.exists():
            FIRST.write_text("1")
            try:
                autostart_set(True)            # по умолчанию программа запускается сама
                self.auto.set(True)
            except OSError:
                pass
        if hidden:
            r.withdraw()

    # окно
    def show(self):
        self.root.after(0, lambda: (self.root.deiconify(), self.root.lift(), self.root.focus_force()))

    def hide(self):
        self.root.withdraw()

    def quit(self):
        os._exit(0)

    # действия
    def new_qr(self):
        """Код кладётся на ретранслятор по сети — делаем в фоне, чтобы окно не замирало."""
        self.qr.configure(image="", text="Готовлю код…", fg=MUTED)

        def work():
            from PIL import Image
            try:
                _uri, path, _code = self.link.make_qr()
                img = Image.open(path)
                img.load()
                img.thumbnail((300, 360))
                self.root.after(0, lambda: self.put_qr(img))
            except Exception as e:
                msg = f"QR не получился: {type(e).__name__}"
                self.root.after(0, lambda: self.qr.configure(image="", text=msg, fg="#c00"))
        threading.Thread(target=work, daemon=True).start()

    def put_qr(self, img):
        from PIL import ImageTk
        self._img = ImageTk.PhotoImage(img)
        self.qr.configure(image=self._img, text="")

    def toggle_auto(self):
        try:
            autostart_set(self.auto.get())
        except OSError:
            self.auto.set(autostart_get())

    def unpair(self, pk):
        st = self.link.load()
        st["devices"] = [d for d in st["devices"] if d["pk"] != pk]
        self.link.save(st)
        self.refresh(once=True)

    def refresh(self, once=False):
        tk = self.tk
        if not claude_path():
            text = "Не найден Claude Code. Установи его с claude.com/download и запусти этот «Пульт» снова."
        else:
            text = "Работает. Окно можно закрыть — программа останется в фоне."
        self.status.configure(text=text)
        devs = self.link.load().get("devices", [])
        key = [d["pk"] for d in devs]
        if key != getattr(self, "_shown", None):
            self._shown = key
            for w in self.phones.winfo_children():
                w.destroy()
            if not devs:
                tk.Label(self.phones, text="Пока ни одного", font=self.f["s"], bg=BG, fg=MUTED).pack(anchor="w")
            for d in devs:
                row = tk.Frame(self.phones, bg=BG)
                row.pack(fill="x", pady=2)
                tk.Label(row, text=d.get("name") or "iPhone", font=self.f["t"], bg=BG, fg=FG).pack(side="left")
                tk.Button(row, text="Отвязать", font=self.f["s"], relief="flat", bg=BG, fg="#c00",
                          activebackground=BG, borderwidth=0,
                          command=lambda pk=d["pk"]: self.unpair(pk)).pack(side="right")
        if not once:
            self.root.after(3000, self.refresh)


def main():
    if already_running():
        return
    hidden = "--hidden" in sys.argv
    start_core()
    start_link()
    w = Window(hidden)
    listen_show(w.show)
    w.root.mainloop()


if __name__ == "__main__":
    main()
