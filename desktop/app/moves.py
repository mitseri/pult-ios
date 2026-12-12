"""Переезды чатов, общие для этой программы и личного пульта на том же ПК.
Если один и тот же чат перевезли обе, живой считается ветка, в журнал которой писали последней."""
from pathlib import Path

PROJECTS = Path.home() / ".claude" / "projects"


def mtime(sid):
    try:
        return max((f.stat().st_mtime for f in PROJECTS.glob(f"*/{sid}.jsonl")), default=0.0)
    except OSError:
        return 0.0


def pick(*sources, age=mtime):
    """Словари moved ({старая: {"to": новая}}) → (nxt {старая: новая}, брошенные ветки)."""
    cand = {}
    for src in sources:
        for old, v in (src or {}).items():
            to = v.get("to") if isinstance(v, dict) else None
            if to and to != old and to not in cand.setdefault(old, []):
                cand[old].append(to)

    def live(sid, seen):
        """Когда последний раз писали в эту ветку или в её продолжения."""
        if sid in seen:
            return 0.0
        seen.add(sid)
        return max([age(sid)] + [live(t, seen) for t in cand.get(sid, ())])

    nxt, lost = {}, set()
    for old, tos in cand.items():
        best = tos[0] if len(tos) == 1 else max(tos, key=lambda t: live(t, {old}))
        nxt[old] = best
        lost.update(t for t in tos if t != best)
    return nxt, lost - set(nxt.values())
