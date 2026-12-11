"""Файлы основного компа: только обычные папки, без ключей и паролей.

Перенесено из старого пульта (26.11); дальше правится здесь.
"""
import os
import re
from pathlib import Path

from paths import projects




def dl_roots():
    h = Path.home()
    cands = [("Загрузки", h / "Downloads"), ("Рабочий стол", h / "Desktop"), ("Рабочий стол (OneDrive)", h / "OneDrive" / "Desktop"),
             ("Документы", h / "Documents"), ("Видео", h / "Videos"), ("Картинки", h / "Pictures"), ("Проекты Claude", projects())]
    seen, out = set(), []
    for name, p in cands:
        try:
            rp = p.resolve()
        except OSError:
            continue
        if rp.is_dir() and rp not in seen:
            seen.add(rp)
            out.append((name, rp))
    return out
DL_DENY = re.compile(r"(^\.env|token|secret|passw|пароль|credential|cookie|api.?key|\.dat$|\.pem$|\.key$|\.kdbx$|\.pfx$|\.db$|\.sqlite3?$|\.npmrc|\.dev\.vars|wrangler\.toml|id_rsa|desk_key|desk_meta|wallet|seed)", re.I)
DL_DENY_DIR = {".ssh", ".git", "AppData", "Library", ".claude", ".gnupg", ".aws"}


def dl_path(raw, want_dir=False):
    raw = str(raw or "")
    if raw.startswith("HOME"):
        raw = str(Path.home()) + raw[4:]
    raw = raw.replace("/", "\\")
    if raw.startswith("\\") or ":" in raw[2:] or not re.match(r"[A-Za-z]:\\", raw):
        raise ValueError("нет файла")
    p = Path(raw).resolve()
    root = next((r for _, r in dl_roots() if p == r or r in p.parents), None)
    if root is None:
        raise ValueError("нет файла")
    for part in p.relative_to(root).parts:
        if part in DL_DENY_DIR or DL_DENY.search(part) or part.startswith("."):
            raise ValueError("нет файла")
    if want_dir:
        if not p.is_dir():
            raise ValueError("нет такой папки")
    elif not p.is_file():
        raise ValueError("нет файла")
    return p


def files_list(d):
    raw = d.get("dir")
    if not raw:
        return {"dir": "", "roots": [{"name": n, "path": str(p)} for n, p in dl_roots()]}
    p = dl_path(raw, want_dir=True)
    dirs, files = [], []
    try:
        for e in os.scandir(p):
            if e.name.startswith(".") or e.name in DL_DENY_DIR or DL_DENY.search(e.name):
                continue
            try:
                if e.is_dir():
                    dirs.append({"name": e.name, "path": e.path})
                elif e.is_file():
                    st = e.stat()
                    files.append({"name": e.name, "path": e.path, "mb": round(st.st_size / 2**20, 2), "t": st.st_mtime})
            except OSError:
                continue
    except OSError:
        raise ValueError("Папка не открылась.")
    dirs.sort(key=lambda x: x["name"].lower())
    files.sort(key=lambda x: -x["t"])
    root = next(((n, r) for n, r in dl_roots() if p == r or r in p.parents), None)
    up = str(p.parent) if root and p != root[1] else ""
    return {"dir": str(p), "up": up, "root": root[0] if root else "", "dirs": dirs[:200], "files": files[:300], "more": len(files) > 300}
