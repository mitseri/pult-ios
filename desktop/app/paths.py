"""Где программа хранит свои файлы. Не в папке программы и не в OneDrive: тут ключ и база."""
import os
import secrets
import sys
from pathlib import Path

MAC = sys.platform == "darwin"
WIN = sys.platform == "win32"

if WIN:
    DATA = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "Pult"
elif MAC:
    DATA = Path.home() / "Library" / "Application Support" / "Pult"
else:
    DATA = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "Pult"
if os.environ.get("PULT_DATA"):
    DATA = Path(os.environ["PULT_DATA"])
DATA.mkdir(parents=True, exist_ok=True)

KEY_FILE = DATA / "main_key.dat"
PORT = int(os.environ.get("PULT_PORT") or 8890)     # не 8790: на этом порту часто уже кто-то сидит


def ensure_key():
    """Главный ключ: создаётся один раз, им связка (link) ходит в ядро. Наружу не уходит."""
    try:
        k = KEY_FILE.read_text(encoding="utf-8").strip()
        if len(k) >= 20:
            return k
    except OSError:
        pass
    k = secrets.token_urlsafe(32)
    KEY_FILE.write_text(k, encoding="utf-8")
    if not WIN:
        os.chmod(KEY_FILE, 0o600)
    return k


def claude_path():
    """Где стоит Claude Code: обычная установка (~/.local/bin), npm, Homebrew или PATH."""
    import shutil
    exe = "claude.exe" if WIN else "claude"
    for p in (Path.home() / ".local" / "bin" / exe,
              Path(os.environ.get("APPDATA") or Path.home()) / "npm" / "claude.cmd",
              Path("/opt/homebrew/bin/claude"), Path("/usr/local/bin/claude"), Path.home() / ".claude" / "local" / "claude"):
        if p.exists():
            return p
    w = shutil.which("claude")
    return Path(w) if w else Path.home() / ".local" / "bin" / exe


FOLDER_FILE = DATA / "projects_folder.txt"            # папка, которую человек выбрал в окне программы


def projects():
    """Где лежат файлы пользователя: тут телефон видит и создаёт проекты. Не выбрана или пропала — Documents/Claude."""
    try:
        s = FOLDER_FILE.read_text(encoding="utf-8").strip()
        if s and Path(s).is_absolute() and Path(s).is_dir():
            return Path(s)
    except OSError:
        pass
    return Path.home() / "Documents" / "Claude"
