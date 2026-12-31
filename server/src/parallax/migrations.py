"""Append-only SQLite revisions. A previous release can still use the original tables."""

import sqlite3

INITIAL = """
CREATE TABLE IF NOT EXISTS records(
    id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL,
    body TEXT NOT NULL, date TEXT NOT NULL, source TEXT NOT NULL, meta TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS recent ON records(kind,date DESC);
CREATE TABLE IF NOT EXISTS turns(
    id TEXT PRIMARY KEY, thread TEXT NOT NULL, question TEXT NOT NULL,
    answer TEXT NOT NULL, date TEXT NOT NULL, result TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS history ON turns(thread,date);
CREATE TABLE IF NOT EXISTS chats(
    id TEXT PRIMARY KEY, title TEXT, archived INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS usage(
    day TEXT, engine TEXT, outcome TEXT, calls INTEGER, seconds REAL, first REAL, emitted INTEGER,
    inputs INTEGER, outputs INTEGER, cached INTEGER, estimated REAL, priced INTEGER,
    PRIMARY KEY(day,engine,outcome)
);
CREATE TABLE IF NOT EXISTS booked(
    uid TEXT PRIMARY KEY,origin TEXT NOT NULL,start TEXT NOT NULL,etag TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_runs(turn TEXT NOT NULL,entry TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS runs_by_turn ON tool_runs(turn);
CREATE TABLE IF NOT EXISTS attention(
    id TEXT PRIMARY KEY,record TEXT NOT NULL,created TEXT NOT NULL,
    status TEXT NOT NULL,summary TEXT,finished TEXT
);
CREATE INDEX IF NOT EXISTS attention_queue ON attention(status,created);
CREATE INDEX IF NOT EXISTS message_context ON records(
    source,json_extract(meta,'$.chat'),date) WHERE kind='message';
CREATE TABLE IF NOT EXISTS handled(id TEXT PRIMARY KEY, date TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS preferences(key TEXT PRIMARY KEY,value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS sync(
    source TEXT PRIMARY KEY, last TEXT, count INTEGER, status TEXT
);
"""

# usage is also written by old releases with positional INSERTs. Keep it intact.
PAIRED_TIMES = """
CREATE TABLE response_times(
    day TEXT NOT NULL, engine TEXT NOT NULL, outcome TEXT NOT NULL,
    calls INTEGER NOT NULL, first REAL NOT NULL, seconds REAL NOT NULL,
    PRIMARY KEY(day,engine,outcome)
);
INSERT INTO response_times
    SELECT day,engine,outcome,calls,first,seconds FROM usage
    WHERE calls=emitted AND emitted>0;
"""

WORKERS = """
CREATE TABLE worker_health(name TEXT PRIMARY KEY, stamp REAL NOT NULL, state TEXT NOT NULL);
"""

MIGRATIONS = (INITIAL, PAIRED_TIMES, WORKERS)


def revision(db):
    # Older installations already use PRAGMA user_version for unrelated history.
    if not db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='bok_schema'"
    ).fetchone():
        return 0
    return db.execute("SELECT max(revision) FROM bok_schema").fetchone()[0] or 0


def migrate(db):
    db.execute("PRAGMA journal_mode=WAL")
    if revision(db) == len(MIGRATIONS):
        return
    # Workers can start together. Recheck the version after obtaining the lock.
    db.execute("BEGIN IMMEDIATE")
    try:
        db.execute("CREATE TABLE IF NOT EXISTS bok_schema(revision INTEGER PRIMARY KEY)")
        version = revision(db)
        if not 0 <= version <= len(MIGRATIONS):
            raise RuntimeError("Unsupported database version")
        for index, script in enumerate(MIGRATIONS[version:], start=version + 1):
            # executescript commits before running. Keep every statement inside the lock.
            statement = ""
            for char in script:
                statement += char
                if char == ";" and sqlite3.complete_statement(statement):
                    db.execute(statement)
                    statement = ""
            if statement.strip():
                raise ValueError("Incomplete migration")
            db.execute("INSERT INTO bok_schema(revision) VALUES(?)", (index,))
        db.commit()
    except BaseException:
        db.rollback()
        raise
