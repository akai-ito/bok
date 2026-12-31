"""Bookmarks point to live objects. Detach a saved reply before removing its thread."""

import json
from sqlite3 import Connection
from uuid import uuid4

from . import files


def save(conn: Connection, *, turn_id: str | None, quote_id: str | None, when: str):
    if bool(turn_id) == bool(quote_id):
        raise ValueError("Select a single reply or quote.")
    conn.execute("BEGIN IMMEDIATE")
    if turn_id:
        found = conn.execute(
            "SELECT 1 FROM turns WHERE id=? AND status='complete' AND trim(answer)!=''", (turn_id,)
        ).fetchone()
    else:
        found = conn.execute("SELECT 1 FROM quotes WHERE id=?", (quote_id,)).fetchone()
    if not found:
        return None
    conn.execute(
        """INSERT INTO saved_items(id,saved_at,turn_id,quote_id) VALUES(?,?,?,?)
                       ON CONFLICT DO NOTHING""",
        (str(uuid4()), when, turn_id, quote_id),
    )
    key = conn.execute(
        "SELECT id FROM saved_items WHERE turn_id=? OR quote_id=?", (turn_id, quote_id)
    ).fetchone()[0]
    files.link_saved(conn, key, turn_id)
    return conn.execute("SELECT * FROM saved_library WHERE id=?", (key,)).fetchone()


def snapshot(conn: Connection, row: dict):
    note = {key: row[key] for key in ("title", "body")}
    note["meta"] = row.get("meta", {})
    conn.execute(
        "INSERT INTO saved_items(id,saved_at,snapshot) VALUES(?,?,?)",
        (row["id"], row["date"], json.dumps(note)),
    )
    files.link_saved(conn, row["id"], note["meta"].get("origin"))


def detach_replies(conn: Connection, thread: str):
    conn.execute(
        """UPDATE saved_items SET
        snapshot=(SELECT json_object('title',substr(question,1,150),'body',answer,
                       'meta',json_object('from','Conversation'))
                  FROM turns WHERE id=turn_id),turn_id=NULL
        WHERE turn_id IN (SELECT id FROM turns WHERE thread=?)""",
        (thread,),
    )
