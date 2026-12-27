import json
import sqlite3
from contextlib import contextmanager
from datetime import UTC, datetime


def stamp():
    return datetime.now(UTC).isoformat()


class Store:
    def __init__(self, home):
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = home / "assistant.sqlite"
        with self.db() as db:
            db.executescript("""
                PRAGMA journal_mode=WAL;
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
                CREATE TABLE IF NOT EXISTS usage(
                    day TEXT, engine TEXT, outcome TEXT, calls INTEGER, seconds REAL, first REAL, emitted INTEGER,
                    inputs INTEGER, outputs INTEGER, cached INTEGER, estimated REAL, priced INTEGER,
                    PRIMARY KEY(day,engine,outcome)
                );
                CREATE TABLE IF NOT EXISTS sync(
                    source TEXT PRIMARY KEY, last TEXT, count INTEGER, status TEXT
                );
            """)

    @contextmanager
    def db(self):
        db = sqlite3.connect(self.path, timeout=6)
        db.row_factory = sqlite3.Row
        try:
            with db:
                yield db
        finally:
            db.close()

    def history(self, thread, n=100):
        with self.db() as db:
            rows = db.execute(
                "SELECT * FROM turns WHERE thread=? ORDER BY date DESC LIMIT ?", (thread, n)
            )
            return [dict(r) | {"result": json.loads(r["result"])} for r in rows][::-1]

    def recover(self):
        with self.db() as db:
            db.execute("""UPDATE turns SET result='{"status":"interrupted"}'
                WHERE json_extract(result,'$.status')='pending'""")

    def existing(self, turn):
        with self.db() as db:
            found = db.execute("SELECT * FROM turns WHERE id=?", (turn,)).fetchone()
            return dict(found) | {"result": json.loads(found["result"])} if found else None

    def begin(self, turn, thread, question):
        with self.db() as db:
            db.execute(
                "INSERT INTO turns VALUES(?,?,?,?,?,?)",
                (turn, thread, question, "", stamp(), json.dumps({"status": "pending"})),
            )

    def finish(self, turn, answer, result, draft=None):
        with self.db() as db:
            if draft:
                db.execute(
                    "INSERT INTO records VALUES(?,?,?,?,?,?,?)",
                    (
                        draft["id"],
                        draft["kind"],
                        draft["title"],
                        draft["body"],
                        draft["date"],
                        draft["source"],
                        json.dumps(draft["meta"]),
                    ),
                )
            db.execute(
                "UPDATE turns SET answer=?, result=? WHERE id=?", (answer, json.dumps(result), turn)
            )

    def interrupt(self, turn):
        with self.db() as db:
            db.execute(
                """UPDATE turns SET result='{"status":"interrupted"}'
                WHERE id=? AND json_extract(result,'$.status')='pending'""",
                (turn,),
            )

    def restricted(self, row):
        seen = set()
        while row:
            if (
                row["kind"] == "message"
                or row["source"] in ("Telegram", "WhatsApp")
                or row["meta"].get("restricted")
                or row["id"] in seen
            ):
                return True
            seen.add(row["id"])
            if not (origin := row["meta"].get("origin")):
                return False
            row = self.get(origin)
        return True

    def search(self, q, kind, limit, offset):
        items = []
        with self.db() as db:
            if not kind or kind == "chat":
                rows = db.execute(
                    """
                    SELECT thread AS id,'chat' AS kind, question AS title,answer AS body,
                           date, 'Chat' AS source, '{}' AS meta
                    FROM (SELECT *,row_number() OVER(PARTITION BY thread ORDER BY date DESC) AS seq
                    FROM turns WHERE instr(lower(question||' '||answer),lower(?))>0)
                    WHERE seq=1 ORDER BY date DESC LIMIT ?""",
                    (q, limit + offset),
                )
                items.extend(dict(r) for r in rows)
            if kind != "chat":
                rows = db.execute(
                    """
                    SELECT * FROM records WHERE (?='' OR kind=?)
                    AND instr(lower(title||' '||body||' '||source),lower(?))>0
                    ORDER BY date DESC,id LIMIT ?""",
                    (kind, kind, q, limit + offset),
                )
                items.extend(dict(r) for r in rows)
        items.sort(key=lambda x: x["date"], reverse=True)
        return [self.unpack(r) for r in items[offset : offset + limit]]

    @staticmethod
    def unpack(row):
        return dict(row) | {"meta": json.loads(row["meta"])}

    def get(self, key):
        with self.db() as db:
            row = db.execute("SELECT * FROM records WHERE id=?", (key,)).fetchone()
            return self.unpack(row) if row else None

    def put(self, rows, *, replace_source=None):
        with self.db() as db:
            if replace_source:
                db.execute("DELETE FROM records WHERE source=? AND kind='event'", (replace_source,))
            db.executemany(
                "INSERT OR REPLACE INTO records VALUES(?,?,?,?,?,?,?)",
                [
                    (
                        r["id"],
                        r["kind"],
                        r["title"],
                        r["body"],
                        r["date"],
                        r["source"],
                        json.dumps(r.get("meta", {})),
                    )
                    for r in rows
                ],
            )

    def delete(self, key):
        with self.db() as db:
            return db.execute(
                "DELETE FROM records WHERE id=? AND kind IN ('draft','saved','workout')", (key,)
            ).rowcount

    def status(self, source, count, state):
        with self.db() as db:
            db.execute(
                "INSERT OR REPLACE INTO sync VALUES(?,?,?,?)", (source, stamp(), count, state)
            )

    def meter(self, engine, outcome, duration, first, usage):
        with self.db() as db:
            db.execute(
                """INSERT INTO usage VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(day,engine,outcome) DO UPDATE SET
                    calls=calls+1,seconds=seconds+excluded.seconds,first=first+excluded.first,
                    emitted=emitted+excluded.emitted,inputs=inputs+excluded.inputs,outputs=outputs+excluded.outputs,
                    cached=cached+excluded.cached,estimated=estimated+excluded.estimated,priced=priced+excluded.priced""",
                (
                    stamp()[:10],
                    engine,
                    outcome,
                    1,
                    duration,
                    first or 0,
                    int(first is not None),
                    usage.get("input", 0),
                    usage.get("output", 0),
                    usage.get("cached", 0),
                    usage.get("cost") or 0,
                    int(usage.get("cost") is not None),
                ),
            )

    def totals(self, days=7):
        with self.db() as db:
            return [
                dict(row)
                for row in db.execute(
                    """
                SELECT engine,sum(calls) AS calls,sum(CASE WHEN outcome='error' THEN calls ELSE 0 END) AS errors,
                sum(CASE WHEN outcome='cancelled' THEN calls ELSE 0 END) AS cancelled,
                round(sum(seconds)/sum(calls),3) AS seconds,
                round(sum(first)/nullif(sum(emitted),0),3) AS first,
                sum(inputs) AS inputs,sum(outputs) AS outputs,sum(cached) AS cached,
                CASE WHEN sum(priced)=sum(calls) THEN sum(estimated) ELSE NULL END AS cost
                FROM usage WHERE day >= date('now',?) GROUP BY engine ORDER BY engine""",
                    (f"-{days - 1} days",),
                )
            ]

    def statuses(self):
        with self.db() as db:
            return [
                dict(r)
                for r in db.execute("""SELECT s.source,s.last,s.status, (SELECT count(*) FROM records
                WHERE source=s.source) AS count FROM sync s ORDER BY s.source""")
            ]

    def dates(self, start, end):
        with self.db() as db:
            return [
                self.unpack(r)
                for r in db.execute(
                    """
                SELECT * FROM records WHERE kind IN ('event','workout','sleep')
                AND date<? AND (date>=? OR json_extract(meta,'$.end')>?) ORDER BY date""",
                    (end, start, start),
                )
            ]
