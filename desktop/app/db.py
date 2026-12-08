"""База нового ядра пульта: один файл SQLite, единственная правда о чатах и ленте.

Пишет только индексатор (один поток), читают обработчики запросов — у каждого своё соединение (WAL).
"""
import sqlite3
from pathlib import Path

HERE = Path(__file__).resolve().parent
from paths import DATA
DB = DATA / "core.db"
SCHEMA_VER = 3          # поменял разбор журналов — подними номер: база пересоберётся сама

SCHEMA = """
CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);

-- одна запись на журнал сессии; offset — докуда журнал уже разобран
CREATE TABLE IF NOT EXISTS sessions(
    sid TEXT PRIMARY KEY, path TEXT NOT NULL,
    size INTEGER DEFAULT 0, offset INTEGER DEFAULT 0, mtime REAL DEFAULT 0,
    chat_id TEXT, seq INTEGER DEFAULT 0,
    cwd TEXT DEFAULT '', first_text TEXT DEFAULT '', first_at REAL DEFAULT 0,
    last_at REAL DEFAULT 0, last_text TEXT DEFAULT '', last_who TEXT DEFAULT '',
    msgs INTEGER DEFAULT 0, ctx INTEGER DEFAULT 0, hide TEXT DEFAULT '',
    entry TEXT DEFAULT '', jtitle TEXT DEFAULT '', atitle TEXT DEFAULT '',
    state TEXT DEFAULT '', note TEXT DEFAULT '');
CREATE INDEX IF NOT EXISTS sessions_chat ON sessions(chat_id, seq);

-- лента: who = me | claude | tool; у tool в text лежит JSON-список действий, n — сколько их было всего
CREATE TABLE IF NOT EXISTS messages(
    id INTEGER PRIMARY KEY, sid TEXT NOT NULL, key TEXT NOT NULL,
    who TEXT NOT NULL, text TEXT NOT NULL, at REAL DEFAULT 0,
    mid INTEGER DEFAULT 0, n INTEGER DEFAULT 0);
CREATE INDEX IF NOT EXISTS messages_sid ON messages(sid, id);

-- чат = цепочка сессий; id чата — id первой сессии цепочки и не меняется при переездах
CREATE TABLE IF NOT EXISTS chats(
    id TEXT PRIMARY KEY, title TEXT, project TEXT, folder TEXT,
    pin INTEGER, archive INTEGER, trash INTEGER, desk INTEGER, service INTEGER DEFAULT 0,
    last_sid TEXT, sessions INTEGER, msgs INTEGER,
    last_at REAL, last_text TEXT, last_who TEXT, read_at REAL DEFAULT 0, ctx INTEGER DEFAULT 0,
    state TEXT DEFAULT '', note TEXT DEFAULT '', ask TEXT DEFAULT '');
CREATE INDEX IF NOT EXISTS chats_last ON chats(archive, last_at);

-- «прочитано» нового ядра (переживает пересборку базы); складывается с отметками старого пульта
CREATE TABLE IF NOT EXISTS reads(chat_id TEXT PRIMARY KEY, at REAL);
"""


def connect():
    con = sqlite3.connect(DB, timeout=30, check_same_thread=False)
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("PRAGMA synchronous=NORMAL")
    return con


def init():
    """Создаёт таблицы; при смене версии разбора — чистит разобранное (журналы прочитаются заново)."""
    con = connect()
    con.executescript(SCHEMA)
    row = con.execute("SELECT v FROM kv WHERE k='schema'").fetchone()
    if not row or int(row["v"]) != SCHEMA_VER:
        con.executescript("DROP TABLE IF EXISTS messages; DROP TABLE IF EXISTS sessions; DROP TABLE IF EXISTS chats;")
        con.executescript(SCHEMA)
        con.execute("INSERT OR REPLACE INTO kv VALUES('schema', ?)", (str(SCHEMA_VER),))
        con.commit()
    if not any(r["name"] == "ask" for r in con.execute("PRAGMA table_info(chats)")):
        con.execute("ALTER TABLE chats ADD COLUMN ask TEXT DEFAULT ''")     # колонка добавляется без повторного разбора журналов
        con.commit()
    return con
