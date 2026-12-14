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

from paths import DATA, MAC, PORT, WIN  # noqa: E402
import access  # noqa: E402
import steps  # noqa: E402

if sys.stdout is None:                      # окно без консоли: печать — в файл
    _lf = DATA / "pult.log"
    if _lf.exists() and _lf.stat().st_size > 1_000_000:
        _lf.unlink()
    sys.stdout = sys.stderr = open(_lf, "a", encoding="utf-8", buffering=1)

SHOW_PORT = PORT + 2                         # второй запуск стучится сюда, чтобы показать окно
APP_ID = "ua.pultclaude.desktop"
FIRST = DATA / "autostart_asked"           # автозапуск включаем сами только в первый раз
SKIP = DATA / "access_skipped"            # на Mac разрешения экрана можно дать позже


# ---------- один экземпляр ----------
def already_running(show=True):
    try:
        with socket.create_connection(("127.0.0.1", SHOW_PORT), timeout=1) as s:
            if show:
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


def task_set(on):
    """Задача «Pult» в планировщике Windows. Программы из ключа Run система придерживает на минуту-две после
    входа, и всё это время телефону не к чему подключаться; задача запускается сразу."""
    import subprocess
    if os.environ.get("PULT_DATA") or os.environ.get("PULT_PORT"):
        return                                          # пробный запуск — настройки системы не трогаем
    cmd = launch_cmd()
    env = dict(os.environ, PULT_EXE=cmd[0], PULT_ARGS=subprocess.list2cmdline(cmd[1:]))
    ps = ('$a = New-ScheduledTaskAction -Execute $env:PULT_EXE -Argument $env:PULT_ARGS;'
          '$t = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\\$env:USERNAME";'
          '$s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries '
          '-ExecutionTimeLimit ([TimeSpan]::Zero) -Priority 4;'
          'Register-ScheduledTask -TaskName Pult -Action $a -Trigger $t -Settings $s -Force | Out-Null'
          ) if on else 'Unregister-ScheduledTask -TaskName Pult -Confirm:$false -ErrorAction SilentlyContinue'
    try:
        subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", ps], env=env,
                       capture_output=True, timeout=60, creationflags=subprocess.CREATE_NO_WINDOW)
    except (OSError, subprocess.SubprocessError) as e:
        print("автозапуск:", type(e).__name__, e, flush=True)      # остаётся ключ Run


def autostart_set(on):
    if WIN:
        threading.Thread(target=task_set, args=(on,), name="autostart").start()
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
        # Две связи с одним ключом выбивают друг друга на ретрансляторе — держит только одна.
        lock = socket.socket()
        while True:
            try:
                lock.bind(("127.0.0.1", link.LOCK_PORT))
                break
            except OSError:
                time.sleep(30)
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
        try:
            import logo
            self._logo = tk.PhotoImage(data=logo.PNG)
            r.iconphoto(True, self._logo)
        except tk.TclError:
            pass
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
        self.upd = tk.Button(r, text="", font=self.f["t"], command=self.do_update, relief="flat", bg=ACCENT,
                             fg="#ffffff", activebackground=ACCENT, activeforeground="#ffffff",
                             padx=14, pady=6, borderwidth=0)
        self._upd_info = None

        self.steps = tk.Frame(r, bg=BG)
        self.steps.pack(fill="x", pady=(14, 0), **pad)

        self.qrbox = tk.Frame(r, bg=BG)
        self.qrhint = tk.Label(self.qrbox, text="", font=self.f["t"], bg=BG, fg=FG, justify="left", wraplength=330)
        self.qrhint.pack(anchor="w")
        self.qr = tk.Label(self.qrbox, bg=BG)
        self.qr.pack(pady=(10, 0))
        tk.Button(self.qrbox, text="Новый код", font=self.f["t"], command=self.new_qr, relief="flat", bg="#f2f2f7",
                  fg=FG, activebackground=LINE, padx=14, pady=4, borderwidth=0).pack(pady=(6, 0))
        self.qrbox.pack(fill="x", pady=(14, 0), **pad)

        tk.Frame(r, height=1, bg=LINE).pack(fill="x", pady=14, **pad)
        self.auto = tk.BooleanVar(value=autostart_get())
        tk.Checkbutton(r, text="Запускать при входе в систему", variable=self.auto, command=self.toggle_auto,
                       font=self.f["t"], bg=BG, fg=FG, activebackground=BG, selectcolor=BG,
                       highlightthickness=0).pack(anchor="w", **pad)
        self.free = tk.BooleanVar(value=access.free_screen())
        tk.Checkbutton(r, text="Управлять с телефона без вопроса", variable=self.free, command=self.toggle_free,
                       font=self.f["t"], bg=BG, fg=FG, activebackground=BG, selectcolor=BG,
                       highlightthickness=0).pack(anchor="w", **pad)
        tk.Label(r, text="Телефоны", font=self.f["t"], bg=BG, fg=MUTED).pack(anchor="w", pady=(12, 4), **pad)
        self.phones = tk.Frame(r, bg=BG)
        self.phones.pack(fill="x", **pad)
        tk.Button(r, text="Выключить программу", font=self.f["s"], command=self.quit, relief="flat", bg=BG,
                  fg=MUTED, activebackground=BG, borderwidth=0).pack(pady=(14, 2))
        from version import VERSION
        tk.Label(r, text=f"Версия {VERSION}", font=self.f["s"], bg=BG, fg=MUTED).pack(pady=(0, 14))
        self.root.after(5000, self.check_update)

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

    # обновления
    def check_update(self):
        def work():
            import update
            try:
                info = update.check()
            except Exception as e:                 # нет сети — попробуем позже
                print("update check:", type(e).__name__, flush=True)
                info = None
            self.root.after(0, lambda: self.show_update(info))
        threading.Thread(target=work, daemon=True, name="update").start()
        self.root.after(6 * 3600 * 1000, self.check_update)

    def show_update(self, info):
        self._upd_info = info
        if info and not self.upd.winfo_ismapped():
            self.upd.configure(text=f"Обновить до версии {info['version']}", state="normal")
            self.upd.pack(anchor="w", padx=24, pady=(10, 0), after=self.status)

    def do_update(self):
        info = self._upd_info
        if not info:
            return
        self.upd.configure(text="Скачиваю обновление…", state="disabled")

        def work():
            import update
            try:
                if update.install(info):
                    self.root.after(1500, self.quit)
                else:
                    self.root.after(0, lambda: self.upd.configure(
                        text="Открой скачанный файл и перетащи Пульт в Программы", state="normal"))
            except Exception as e:
                msg = f"Не скачалось ({type(e).__name__}) — ещё раз"
                self.root.after(0, lambda: self.upd.configure(text=msg, state="normal"))
        threading.Thread(target=work, daemon=True).start()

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

    def toggle_free(self):
        try:
            access.free_screen(self.free.get())
        except OSError:
            pass
        self.free.set(access.free_screen())

    def unpair(self, pk):
        st = self.link.load()
        st["devices"] = [d for d in st["devices"] if d["pk"] != pk]
        self.link.save(st)
        self.refresh(once=True)

    def skip_access(self):
        SKIP.write_text("1")
        self.refresh(once=True)

    def draw_steps(self, devs):
        """Шаги мастера: готовые с галочкой, текущий раскрыт с кнопкой, следующие серые."""
        tk = self.tk
        plan = steps.plan(devs, SKIP.exists())
        cur = next((i for i, st in enumerate(plan) if not st[2]), None)
        sig = [st[2] for st in plan] + [cur]
        if sig == getattr(self, "_sig", None):
            return cur
        self._sig = sig
        for w in self.steps.winfo_children():
            w.destroy()
        if cur is None:
            self.status.configure(text="Всё готово. Окно можно закрыть — программа работает в фоне.")
        else:
            self.status.configure(text=f"Настройка: шаг {cur + 1} из {len(plan)}. Программа сама проверит каждый шаг.")
        for i, (key, title, done, hint, btn, act) in enumerate(plan):
            row = tk.Frame(self.steps, bg=BG)
            row.pack(fill="x", pady=3)
            on = i == cur
            mark = "✓" if done else str(i + 1)
            tk.Label(row, text=mark, width=2, font=self.f["t"], bg=ACCENT if (on or done) else LINE,
                     fg="#fff" if (on or done) else MUTED).pack(side="left", anchor="n")
            col = tk.Frame(row, bg=BG)
            col.pack(side="left", fill="x", padx=(10, 0))
            tk.Label(col, text=title, font=self.f["t"] if not on else (self.f["t"][0], 12, "bold"), bg=BG,
                     fg=FG if (on or done) else MUTED).pack(anchor="w")
            if on and cur is not None:
                tk.Label(col, text=hint, font=self.f["s"], bg=BG, fg=MUTED, justify="left",
                         wraplength=290).pack(anchor="w", pady=(2, 0))
                bar = tk.Frame(col, bg=BG)
                bar.pack(anchor="w", pady=(6, 2))
                if btn:
                    tk.Button(bar, text=btn, font=self.f["t"], command=act, relief="flat", bg=ACCENT, fg="#fff",
                              activebackground="#0060df", activeforeground="#fff", padx=14, pady=4,
                              borderwidth=0).pack(side="left")
                if key == "access":
                    tk.Button(bar, text="Позже", font=self.f["s"], command=self.skip_access, relief="flat", bg=BG,
                              fg=MUTED, activebackground=BG, borderwidth=0).pack(side="left", padx=(10, 0))
                if key in ("install", "login"):
                    tk.Button(bar, text="Инструкция", font=self.f["s"], command=lambda: steps.open_url(steps.GUIDE),
                              relief="flat", bg=BG, fg=ACCENT, activebackground=BG,
                              borderwidth=0).pack(side="left", padx=(10, 0))
        phone = cur is None or plan[cur][0] == "phone"
        if phone:
            if cur is None:
                self.qrhint.configure(text="Добавить ещё iPhone — отсканируй QR или введи код:")
                self.qrhint.pack(anchor="w", before=self.qr)
            else:
                self.qrhint.pack_forget()      # подсказка уже есть в самом шаге
            self.qrbox.pack(fill="x", pady=(14, 0), padx=24, after=self.steps)
        else:
            self.qrbox.pack_forget()
        return cur

    def refresh(self, once=False):
        tk = self.tk
        devs = self.link.load().get("devices", [])
        try:
            self.draw_steps(devs)
        except Exception as e:                    # мастер не должен ронять окно
            self.status.configure(text=f"Проверка шагов: {type(e).__name__}")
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
            self.root.after(2000, self.refresh)


def main():
    hidden = "--hidden" in sys.argv
    if already_running(show=not hidden):
        return
    start_core()
    start_link()
    if WIN and autostart_get():                        # и тем, кто включил автозапуск раньше
        threading.Thread(target=task_set, args=(True,), daemon=True, name="autostart").start()
    w = Window(hidden)
    listen_show(w.show)
    w.root.mainloop()


if __name__ == "__main__":
    main()
