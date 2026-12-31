"""Write to domain tables. The Library view is read-only and has no state of its own."""

import json
from sqlite3 import Connection, Row
from typing import TypedDict

from . import discoveries, files, saved


class LibraryItem(TypedDict):
    id: str
    kind: str
    title: str
    body: str
    date: str
    source: str
    meta: dict


TABLES = {
    "mail": "mail",
    "message": "messages",
    "contact": "contacts",
    "event": "events",
    "sleep": "sleep_sessions",
    "workout": "workouts",
    "draft": "drafts",
    "queued": "drafts",
    "mailbox": "drafts",
}


def unpack(row: Row) -> dict:
    fields = dict(row)
    for name in (
        "provider",
        "message_id",
        "mail_uid",
        "chat_id",
        "outgoing",
        "reply_id",
        "uid",
        "ends_at",
        "occurrence",
        "origin_id",
        "duration_seconds",
    ):
        fields.pop(name, None)
    fields["meta"] = json.loads(row["meta"])
    return fields


def write(conn: Connection, row: LibraryItem, *, insert_only: bool = False):
    kind = row["kind"]
    if kind == "discovery":
        discoveries.store(conn, row, insert_only=insert_only)
        return
    if kind == "saved":
        saved.snapshot(conn, row)
        return
    table = TABLES[kind]
    columns = ["id", "title", "body", "date", "source"]
    if table == "drafts":
        columns.append("kind")
    values = [row[field] for field in columns]
    columns.append("meta")
    values.append(json.dumps(row.get("meta", {})))
    action = (
        "DO NOTHING"
        if insert_only
        else "DO UPDATE SET " + ", ".join(f"{name}=excluded.{name}" for name in columns[1:])
    )
    result = conn.execute(
        f"INSERT INTO {table} ({','.join(columns)}) VALUES ({','.join('?' for _ in columns)}) ON CONFLICT(id) {action}",
        values,
    )
    if result.rowcount:
        files.index_record(conn, row)


def remove(conn: Connection, key: str) -> int:
    files.unlink(conn, "saved", key)
    for statement in (
        "DELETE FROM saved_items WHERE id=?",
        "DELETE FROM drafts WHERE id=? AND kind='draft'",
        "DELETE FROM workouts WHERE id=?",
    ):
        if conn.execute(statement, (key,)).rowcount:
            return 1
    return 0
