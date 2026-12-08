"""Настройки чата: модель, усилие и галочки доступа. Лежат в own.json (пишет только runner), читают все."""
import json
from pathlib import Path

OWN_FILE = Path(__file__).resolve().parent / "own.json"
MODELS = {"sonnet": "claude-sonnet-5-5", "opus": "claude-opus-5-5", "fable": "claude-fable-5-2", "haiku": "claude-haiku-5-5"}
EFFORTS = ("", "low", "medium", "high", "xhigh", "max")      # "" — как решит сама программа
FLAGS = ("full", "mail", "send")
LISTS = ("accounts",)                 # списки строк: аккаунты для входа
DEFAULT = {"model": "sonnet", "effort": "", "full": False, "mail": False, "send": False, "accounts": []}


def clean(d):
    """Только известные поля с допустимыми значениями."""
    d = d if isinstance(d, dict) else {}
    out = {}
    if d.get("model") in MODELS:
        out["model"] = d["model"]
    if isinstance(d.get("effort"), str) and d["effort"] in EFFORTS:
        out["effort"] = d["effort"]
    for k in FLAGS:
        if isinstance(d.get(k), bool):
            out[k] = d[k]
    for k in LISTS:
        if isinstance(d.get(k), list):
            out[k] = list(dict.fromkeys(x.strip()[:60] for x in d[k] if isinstance(x, str) and x.strip()))[:20]
    return out


def read_own():
    try:
        j = json.loads(OWN_FILE.read_text(encoding="utf-8"))
        return j if isinstance(j, dict) else {}
    except (OSError, ValueError):
        return {}


def defaults(own):
    return {**DEFAULT, **clean(own.get("defaults"))}


def of(own, sid, meta=None):
    """Что действует в чате: своя настройка чата, иначе модель из старого пульта, иначе общая."""
    out = defaults(own)
    old = (((meta or {}).get("chats") or {}).get(sid) or {}).get("model")
    if old in MODELS:
        out["model"] = old
    out.update(clean((own.get("chats") or {}).get(sid)))
    return out
