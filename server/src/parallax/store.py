from datetime import UTC, datetime

from . import monitoring
from .database import library, settings
from .database.chats import Chats
from .database.connection import Database


def stamp():
    return datetime.now(UTC).isoformat()


def job_id(row):
    from .mail import identifier

    if row["kind"] == "mail":
        return row["id"]
    return identifier(row["id"], row["body"], row["title"])


class Store(Database):
    def __init__(self, home):
        super().__init__(home)
        self.chats = Chats(self)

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

    def search(
        self, q, kind, limit, offset, *, include_hidden=False, model=False, start=None, end=None
    ):
        items = []
        with self.db() as db:
            if not kind or kind == "chat":
                items.extend(
                    self.chats.matching(db, q, limit + offset, model=model, start=start, end=end)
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
                    f"SELECT * FROM library WHERE {where} ORDER BY lower(title)=lower(nullif(?,'')) DESC,date DESC,id DESC LIMIT ?",
                    (*values, q, limit + offset),
                )
                items.extend(dict(r) for r in rows)
        items.sort(key=lambda x: x["date"], reverse=True)
        return [self.unpack(r) for r in items[offset : offset + limit]]

    unpack = staticmethod(library.unpack)

    def get(self, key):
        with self.db() as db:
            row = db.execute("SELECT * FROM library WHERE id=?", (key,)).fetchone()
            return self.unpack(row) if row else None

    def receipts(self, value=None):
        with self.db() as db:
            return settings.receipts(db, value)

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
            activation = settings.attention_enabled(db) if live else None
            if mail_cursor:
                db.execute(
                    """INSERT INTO mailbox_sync(account_id,folder,uid_validity,last_uid) VALUES(?,?,?,?)
                              ON CONFLICT(account_id,folder) DO UPDATE SET
                                uid_validity=excluded.uid_validity, last_uid=max(last_uid, excluded.last_uid)""",
                    mail_cursor,
                )
                if incoming and not activation:
                    from .review import prepare

                    prepare(db, rows)
            if replace_source:
                from .review import changes, prepare

                db.execute("BEGIN IMMEDIATE")
                existing = [
                    self.unpack(r)
                    for r in db.execute("SELECT * FROM events WHERE source=?", (replace_source,))
                ]
                changes(existing, [r for r in rows if r["kind"] == "event"])
                prepare(db, [r for r in rows if r["kind"] == "mail"])
                db.execute("DELETE FROM events WHERE source=?", (replace_source,))
            for row in rows:
                library.write(db, row, insert_only=insert_only)

            if activation:

                def eligible(r):
                    if r["kind"] == "mail" and mail_cursor:
                        when = r["meta"].get("received")
                        return bool(when and when[:19] >= activation[:19])
                    return r["kind"] in ("mail", "message")

                db.executemany(
                    """INSERT OR IGNORE INTO attention(id,record,created,status)
                   VALUES(?,?,?,'pending')""",
                    [(job_id(r), r["id"], stamp()) for r in rows if eligible(r)],
                )

    def delete(self, key):
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            return library.remove(db, key)

    def status(self, source, count, state):
        with self.db() as db:
            db.execute(
                "INSERT OR REPLACE INTO sync VALUES(?,?,?,?)", (source, stamp(), count, state)
            )

    def stopped(self, source, reason):
        monitoring.event(
            "sync_stopped",
            source=monitoring.SOURCES.get(source, "other"),
            retrying="reconnecting" in reason,
        )
        # A failed attempt says nothing about the age of the records still on disk.
        with self.db() as db:
            db.execute(
                """INSERT INTO sync(source,last,count,status) VALUES(?,NULL,0,?)
                   ON CONFLICT(source) DO UPDATE SET status=excluded.status""",
                (source, "Stopped · " + reason),
            )

    def statuses(self):
        with self.db() as db:
            return [
                dict(r)
                for r in db.execute("""SELECT s.source,s.last,s.status, CASE WHEN s.source IN ('Telegram','WhatsApp','Calendar') OR
                    s.source LIKE '% Inbox' OR s.source LIKE '% Sent'
                THEN (SELECT count(*) FROM library WHERE source=s.source)
                ELSE s.count END AS count FROM sync s ORDER BY s.source""")
            ]

    def dates(self, start, end):
        with self.db() as db:
            return [
                self.unpack(r)
                for r in db.execute(
                    """
                SELECT * FROM library WHERE kind IN ('event','workout','sleep')
                AND date<? AND (date>=? OR json_extract(meta,'$.end')>?) ORDER BY date""",
                    (end, start, start),
                )
            ]
