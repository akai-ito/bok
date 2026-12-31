"""Conversations, turn lifecycle and visible search results."""

import json
import re
from datetime import UTC, datetime
from sqlite3 import Row
from typing import TypedDict

from . import files, library, saved
from .connection import Database


class Turn(TypedDict):
    id: str
    thread: str
    question: str
    answer: str
    date: str
    result: dict


def decode(row: Row) -> Turn:
    return Turn(
        id=row["id"],
        thread=row["thread"],
        question=row["question"],
        answer=row["answer"],
        date=row["date"],
        result=json.loads(row["result"]),
    )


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


class Chats:
    def __init__(self, database: Database):
        self.database = database

    def latest_update(self) -> dict | None:
        with self.database.db() as conn:
            latest = conn.execute("""SELECT substr(answer,1,300) AS body,date FROM turns
                WHERE thread=(SELECT id FROM chats WHERE kind='updates')
                AND json_extract(result,'$.update')=1 AND answer!=''
                ORDER BY date DESC LIMIT 1""").fetchone()
            return dict(latest) if latest else None

    def visible_thread(self, turn: str):
        with self.database.db() as conn:
            return conn.execute(
                """SELECT t.thread,c.title,t.date FROM turns t
                   JOIN chats c ON c.id=t.thread WHERE t.id=? AND c.archived=0
                   AND t.status='complete'""",
                (turn,),
            ).fetchone()

    def history(self, thread: str, n: int = 100, *, completed_only: bool = False) -> list[Turn]:
        with self.database.db() as db:
            rows = db.execute(
                """SELECT id,thread,question,answer,date,result FROM turns WHERE thread=?
                   AND (?=0 OR status='complete')
                   ORDER BY date DESC LIMIT ?""",
                (thread, completed_only, n),
            )
            return [decode(r) for r in rows][::-1]

    def conversation_history(self, thread: str) -> list[Turn]:
        """Keep final user input even when a call ended before the answer.

        Older call records have model and tools but no explicit input marker.
        A cancelled text draft, pending turn or partial assistant reply is not context.
        """
        with self.database.db() as db:
            rows = db.execute(
                """SELECT id,thread,question,answer,date,result FROM turns WHERE thread=? AND (
                    status='complete'
                    OR (status='interrupted' AND (
                        json_extract(result,'$.voiceInput') IN ('speech','liveText')
                        OR (json_type(result,'$.tools')='array'
                            AND json_type(result,'$.model')='text')
                    )))
                    ORDER BY date DESC, rowid DESC LIMIT 6""",
                (thread,),
            )
            turns = [decode(row) for row in rows][::-1]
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
        with self.database.db() as db:
            db.execute("""UPDATE turns SET result='{"status":"interrupted"}'
                WHERE status='pending'""")

    def existing(self, turn: str) -> Turn | None:
        with self.database.db() as db:
            found = db.execute(
                "SELECT id,thread,question,answer,date,result FROM turns WHERE id=?", (turn,)
            ).fetchone()
            return decode(found) if found else None

    def begin(self, turn: str, thread: str, question: str) -> None:
        with self.database.db() as db:
            db.execute(
                "INSERT INTO chats(id) VALUES(?) ON CONFLICT(id) DO UPDATE SET archived=0",
                (thread,),
            )
            db.execute(
                "INSERT INTO turns(id,thread,question,answer,date,result) VALUES(?,?,?,?,?,?)",
                (
                    turn,
                    thread,
                    question,
                    "",
                    datetime.now(UTC).isoformat(),
                    json.dumps({"status": "pending"}),
                ),
            )

    def finish(self, turn, answer, result, draft=None, title=None):
        with self.database.db() as db:
            if draft:
                library.write(db, draft)
            files.link_turn(db, turn, result)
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
        with self.database.db() as db:
            db.execute(
                """UPDATE turns SET answer=?,result=?
                WHERE id=? AND status='pending'""",
                (
                    partial,
                    json.dumps({"status": "interrupted", **({"steers": steers} if steers else {})}),
                    turn,
                ),
            )

    def recent(self, limit, offset=0, archived=False):
        with self.database.db() as db:
            rows = db.execute(
                """
                SELECT chats.id, 'chat' AS kind, coalesce(chats.title,'New chat') AS title,
                       '' AS body,max(turns.date) AS date,'Chat' AS source,'{}' AS meta
                FROM chats JOIN turns ON chats.id=turns.thread WHERE archived=?
                GROUP BY chats.id ORDER BY date DESC,chats.id LIMIT ? OFFSET ?
            """,
                (archived, limit, offset),
            )
            return [library.unpack(row) for row in rows]

    def edit(self, thread, *, title=None, archived=None, delete=False):
        with self.database.db() as db:
            if delete:
                db.execute("BEGIN IMMEDIATE")
                saved.detach_replies(db, thread)
                for (turn,) in db.execute("SELECT id FROM turns WHERE thread=?", (thread,)):
                    files.unlink(db, "turn", turn)
                    db.execute("DELETE FROM tool_runs WHERE turn=?", (turn,))
                return db.execute("DELETE FROM chats WHERE id=?", (thread,)).rowcount
            return db.execute(
                """
              UPDATE chats SET title=coalesce(?,title), archived=coalesce(?,archived)
                WHERE id=?""",
                (title, archived, thread),
            ).rowcount

    @staticmethod
    def matching(db, q, limit, *, model=False, turn=None, start=None, end=None):
        # Search questions and visible replies. Never index generated code or tool metadata.
        rows = db.execute(
            """
            WITH content AS (
              SELECT turns.rowid AS seq, turns.id, thread, question ||
                coalesce((SELECT ' ' || group_concat(json_extract(value,'$.text'),' ') FROM
                  json_each(result,'$.steers')), '') AS question, date,chats.title, answer ||
                coalesce(' ' || nullif(json_extract(result, '$.canvas.captions'),''), '') AS content
              FROM turns JOIN chats ON turns.thread=chats.id AND chats.archived=0
              WHERE (NOT :model OR status='complete')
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
