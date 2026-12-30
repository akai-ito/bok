import json
import re
import sqlite3
from contextlib import contextmanager
from datetime import UTC, datetime


def stamp():
    return datetime.now(UTC).isoformat()


def job_id(row):
    from .mail import identifier

    if row["kind"] == "mail":
        return row["id"]
    return identifier(row["id"], row["body"], row["title"])


def topic(question, answer=""):
    heading = re.match(r"^#{1,3} (.{1,72})$", answer, re.MULTILINE)
    if heading:
        return heading[1]
    short = re.sub(
        r"^(?:(?:hi|hey|hello|please|well|so|okay|actually|um|i was wondering if|(?:could|would|can) you|help me|show me|tell me about|i was thinking (?:of|about))[\s,.!]+)+",
        "",
        question.strip(),
        flags=re.IGNORECASE,
    )
    short = re.sub(
        r"^(?:what do you know about|when is|where is|what is|what are|tell me everything about|find out about|you should know that)\s+(?:my\s+)?",
        "",
        short,
        flags=re.IGNORECASE,
    )
    segments = re.split(r"[?!]|\.\s", short, maxsplit=2)
    short = segments[0].strip()
    if short.casefold() in {"me", "myself", "help", "read only"} and len(segments) > 1:
        short = segments[1].strip() or short
    words = (short or question).split()
    title = " ".join(words[:9])[:64].strip(" ,?.")
    return title[:1].upper() + title[1:] if title else "New chat"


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

    def history(self, thread, n=100, *, completed_only=False):
        with self.db() as db:
            rows = db.execute(
                """SELECT * FROM turns WHERE thread=?
                   AND (?=0 OR coalesce(json_extract(result,'$.status'),'complete')='complete')
                   ORDER BY date DESC LIMIT ?""",
                (thread, completed_only, n),
            )
            return [dict(r) | {"result": json.loads(r["result"])} for r in rows][::-1]

    def conversation_history(self, thread):
        """Keep final user input even when a call ended before the answer.

        Older call records have model and tools but no explicit input marker.
        A cancelled text draft, pending turn or partial assistant reply is not context.
        """
        with self.db() as db:
            rows = db.execute(
                """SELECT * FROM turns WHERE thread=? AND (
                    coalesce(json_extract(result,'$.status'),'complete')='complete'
                    OR (json_extract(result,'$.status')='interrupted' AND (
                        json_extract(result,'$.voiceInput') IN ('speech','liveText')
                        OR (json_type(result,'$.tools')='array'
                            AND json_type(result,'$.model')='text')
                    )))
                    ORDER BY date DESC, rowid DESC LIMIT 6""",
                (thread,),
            )
            turns = [dict(row) | {"result": json.loads(row["result"])} for row in rows][::-1]
        for turn in turns:
            result = turn["result"]
            if result.get("status") == "interrupted":
                turn["answer"] = ""
            if not result.get("voiceInput") and (result.get("binding") or not result.get("model")):
                continue
            notes = []
            for step in result.get("tools", []):
                if step.get("state") == "started":
                    notes.append(
                        "An operation had no confirmed result. Check the source before retrying."
                    )
                elif step.get("state") == "finished" and step.get("outcome"):
                    status = "failed" if step.get("failed") else "returned"
                    notes.append(f"{step.get('label', 'Tool')} {status} {step['outcome'][:200]}")
            if notes:
                turn["answer"] += "\n[Call activity, for context only] " + " · ".join(notes[-8:])
        return turns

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
                "INSERT INTO chats(id) VALUES(?) ON CONFLICT(id) DO UPDATE SET archived=0",
                (thread,),
            )
            db.execute(
                "INSERT INTO turns VALUES(?,?,?,?,?,?)",
                (turn, thread, question, "", stamp(), json.dumps({"status": "pending"})),
            )

    def finish(self, turn, answer, result, draft=None, title=None):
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

            first = db.execute(
                "SELECT thread,question FROM turns WHERE thread=(SELECT thread FROM turns WHERE id=?) ORDER BY rowid LIMIT 1",
                (turn,),
            ).fetchone()
            if title and (
                first["question"].strip().startswith(title.strip().rstrip("…"))
                or len(title) > 64
                or title.endswith("?")
            ):
                title = None
            heading = (result.get("canvas") or {}).get("heading")
            current = title or heading or topic(first["question"], answer)
            written = db.execute(
                "UPDATE chats SET title=? WHERE id=? AND title IS NULL",
                (current, first["thread"]),
            )
            if written.rowcount and not heading and not result.get("update"):
                return current

    def interrupt(self, turn, partial="", steers=None):
        with self.db() as db:
            db.execute(
                """UPDATE turns SET answer=?,result=?
                WHERE id=? AND json_extract(result,'$.status')='pending'""",
                (
                    partial,
                    json.dumps({"status": "interrupted", **({"steers": steers} if steers else {})}),
                    turn,
                ),
            )

    def restricted(self, row):
        from . import setup

        if setup.load(self.path.parent)["complete"]:
            return False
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

    def recent_chats(self, limit, offset=0, archived=False):
        with self.db() as db:
            rows = db.execute(
                """
                SELECT chats.id, 'chat' AS kind, coalesce(chats.title,'New chat') AS title,
                       '' AS body,max(turns.date) AS date,'Chat' AS source,'{}' AS meta
                FROM chats JOIN turns ON chats.id=turns.thread WHERE archived=?
                GROUP BY chats.id ORDER BY date DESC,chats.id LIMIT ? OFFSET ?
            """,
                (archived, limit, offset),
            )
            return [self.unpack(row) for row in rows]

    def edit_chat(self, thread, *, title=None, archived=None, delete=False):
        with self.db() as db:
            if delete:
                db.execute("DELETE FROM turns WHERE thread=?", (thread,))
                return db.execute("DELETE FROM chats WHERE id=?", (thread,)).rowcount
            return db.execute(
                """
              UPDATE chats SET title=coalesce(?,title), archived=coalesce(?,archived)
                WHERE id=?""",
                (title, archived, thread),
            ).rowcount

    @staticmethod
    def matching_chats(db, q, limit, *, model=False, turn=None, start=None, end=None):
        # Search questions and visible replies. Never index generated code or tool metadata.
        rows = db.execute(
            """
            WITH content AS (
              SELECT turns.rowid AS seq, turns.id, thread, question ||
                coalesce((SELECT ' ' || group_concat(json_extract(value,'$.text'),' ') FROM
                  json_each(result,'$.steers')), '') AS question, date,chats.title, answer ||
                coalesce(' ' || nullif(json_extract(result, '$.canvas.captions'),''), '') AS content
              FROM turns JOIN chats ON turns.thread=chats.id AND chats.archived=0
              WHERE (NOT :model OR json_extract(result,'$.status')='complete')
                AND (:turn IS NULL OR turns.id=:turn)
                AND (:start IS NULL OR date>=:start) AND (:end IS NULL OR date<:end)
            ), matched AS (
              SELECT *, row_number() OVER (PARTITION BY thread ORDER BY instr(lower(question||' '||content),lower(:q))>0 DESC,date DESC, seq DESC) AS rank
              FROM content
              WHERE :q = '' OR instr(lower(question||' '||content||' '||coalesce(title,'')),lower(:q))>0
            )
            SELECT CASE WHEN :model THEN 'chat-'||id ELSE thread END AS id,
              'chat' AS kind, coalesce(title,'New chat') AS title,
              CASE WHEN :model THEN 'Owner: ' || question || char(10) || 'Bok: ' || content
                   ELSE question || ' ' || content END AS body,date,
              'Chat' AS source, json_object('match',id) AS meta
            FROM matched WHERE rank=1
            ORDER BY lower(coalesce(title,''))=lower(nullif(:q,'')) DESC,date DESC,id DESC LIMIT :limit
            """,
            {"q": q, "limit": limit, "model": model, "turn": turn, "start": start, "end": end},
        )
        for row in rows:
            item = dict(row)
            if not q:
                item["meta"] = "{}"
            if turn:
                yield item
                continue
            for field in ("title", "body"):
                text = item[field]
                offset = max(0, text.lower().find(q.lower()) - 34) if q else 0
                item[field] = ("…" if offset else "") + text[
                    offset : offset + max(190, len(q) + 68)
                ]
            yield item

    def search(
        self, q, kind, limit, offset, *, include_hidden=False, model=False, start=None, end=None
    ):
        items = []
        with self.db() as db:
            if not kind or kind == "chat":
                items.extend(
                    self.matching_chats(db, q, limit + offset, model=model, start=start, end=end)
                )
            if kind != "chat":
                # Filter before pagination. A year of upcoming events or a busy message
                # thread used to fill pages with records that couldn't be attached.
                filters, values = [], []
                from . import setup

                if kind == "attach" and setup.load(self.path.parent)["complete"]:
                    filters.append(
                        "kind IN ('saved','discovery','mail','event','workout','message')"
                    )
                elif kind == "attach":
                    filters.extend(
                        [
                            "kind IN ('saved','discovery','mail','event','workout')",
                            "coalesce(json_extract(meta,'$.restricted'),0) = 0",
                            "source NOT IN ('Telegram','WhatsApp')",
                        ]
                    )
                elif kind:
                    filters.append("kind=?")
                    values.append(kind)
                if not include_hidden:
                    filters.append(
                        "(kind!='discovery' OR coalesce(json_extract(meta,'$.state'),'new')!='dismissed')"
                    )
                if start:
                    filters.append("date>=?")
                    values.append(start)
                if end:
                    filters.append("date<?")
                    values.append(end)
                if kind in ("", "attach") or (model and kind == "discovery"):
                    filters.append(
                        "(kind!='discovery' OR coalesce(json_extract(meta,'$.state'),'new')!='saved')"
                    )
                    if not q:
                        filters.append("(kind!='event' OR substr(date,1,10)<=date('now'))")
                if q:
                    filters.append("instr(lower(title||' '||body||' '||source),lower(?))>0")
                    values.append(q)
                where = " AND ".join(filters) or "1"
                rows = db.execute(
                    f"SELECT * FROM records WHERE {where} ORDER BY lower(title)=lower(nullif(?,'')) DESC,date DESC,id DESC LIMIT ?",
                    (*values, q, limit + offset),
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

    def model_preferences(self, purpose=None, model=None):
        with self.db() as db:
            if purpose is not None:
                db.execute(
                    "INSERT OR REPLACE INTO preferences VALUES (?,?)", ("model." + purpose, model)
                )
            return {
                key[6:]: value
                for key, value in db.execute(
                    "SELECT key,value FROM preferences WHERE key LIKE 'model.%'"
                )
            }

    def receipts(self, value=None):
        with self.db() as db:
            if value is True:
                db.execute("INSERT OR IGNORE INTO preferences VALUES('receipts',?)", (stamp(),))
            elif value is False:
                db.execute("DELETE FROM preferences WHERE key='receipts'")
            return (
                db.execute("SELECT 1 FROM preferences WHERE key='receipts'").fetchone() is not None
            )

    def put(
        self,
        rows,
        *,
        replace_source=None,
        insert_only=False,
        mail_cursor=None,
        incoming=False,
        live=False,
    ):
        with self.db() as db:
            if mail_cursor:
                db.execute("BEGIN IMMEDIATE")
            activation = (
                db.execute("SELECT value FROM preferences WHERE key='attention.start'").fetchone()
                if live
                else None
            )
            if mail_cursor:
                db.execute("INSERT OR REPLACE INTO preferences VALUES(?,?)", mail_cursor)
                if incoming and not activation:
                    from .review import prepare

                    prepare(db, rows)
            if replace_source:
                from .review import changes, prepare

                db.execute("BEGIN IMMEDIATE")
                existing = [
                    self.unpack(r)
                    for r in db.execute(
                        "SELECT * FROM records WHERE source=? AND kind='event'", (replace_source,)
                    )
                ]
                changes(existing, [r for r in rows if r["kind"] == "event"])
                prepare(db, [r for r in rows if r["kind"] == "mail"])
                db.execute("DELETE FROM records WHERE source=? AND kind='event'", (replace_source,))
            db.executemany(
                (
                    "INSERT OR IGNORE INTO records VALUES(?,?,?,?,?,?,?)"
                    if insert_only
                    else "INSERT OR REPLACE INTO records VALUES(?,?,?,?,?,?,?)"
                ),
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

            if activation:

                def eligible(r):
                    if r["kind"] == "mail" and mail_cursor:
                        when = r["meta"].get("received")
                        return bool(when and when[:19] >= activation[0][:19])
                    return r["kind"] in ("mail", "message")

                db.executemany(
                    """INSERT OR IGNORE INTO attention(id,record,created,status)
                   VALUES(?,?,?,'pending')""",
                    [(job_id(r), r["id"], stamp()) for r in rows if eligible(r)],
                )

    def delete(self, key):
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute(
                """UPDATE records SET meta=json_set(meta,'$.state','new')
                         WHERE id=(SELECT json_extract(meta,'$.origin') FROM records WHERE id=? AND kind='saved')
                         AND kind='discovery' AND json_extract(meta,'$.state')='saved'""",
                (key,),
            )
            return db.execute(
                "DELETE FROM records WHERE id=? AND kind IN ('draft','saved','workout')", (key,)
            ).rowcount

    def status(self, source, count, state):
        with self.db() as db:
            db.execute(
                "INSERT OR REPLACE INTO sync VALUES(?,?,?,?)", (source, stamp(), count, state)
            )

    def stopped(self, source, reason):
        # A failed attempt says nothing about the age of the records still on disk.
        with self.db() as db:
            db.execute(
                """INSERT INTO sync(source,last,count,status) VALUES(?,NULL,0,?)
                   ON CONFLICT(source) DO UPDATE SET status=excluded.status""",
                (source, "Stopped · " + reason),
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
                for r in db.execute("""SELECT s.source,s.last,s.status, CASE WHEN s.source IN ('Telegram','WhatsApp','Calendar') OR
                    s.source LIKE '% Inbox' OR s.source LIKE '% Sent'
                THEN (SELECT count(*) FROM records WHERE source=s.source)
                ELSE s.count END AS count FROM sync s ORDER BY s.source""")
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
