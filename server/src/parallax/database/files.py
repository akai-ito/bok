"""File identity is independent of a particular message, turn or saved item."""

import json
from collections.abc import Iterable
from datetime import UTC, datetime
from pathlib import Path
from sqlite3 import Connection
from uuid import uuid4

from sqlalchemy import CheckConstraint, Column, ForeignKey, Index, Integer, Table, Text

from .base import metadata

files = Table(
    "files",
    metadata,
    Column("id", Text, primary_key=True),
    Column("sha256", Text, nullable=False, index=True),
    Column("bytes", Integer, nullable=False),
    Column("name", Text, nullable=False),
    Column("mime", Text, nullable=False),
    Column("workspace_path", Text),
    Column("role", Text, nullable=False),
    Column("created_at", Text, nullable=False),
    CheckConstraint("length(sha256) = 64 AND bytes > 0", name="valid_content"),
    CheckConstraint("role IN ('upload','published','attachment')", name="known_role"),
)

turn_files = Table(
    "turn_files",
    metadata,
    Column("turn_id", Text, ForeignKey("turns.id", ondelete="CASCADE"), primary_key=True),
    Column("role", Text, primary_key=True),
    Column("position", Integer, primary_key=True),
    Column("file_id", Text, ForeignKey("files.id"), nullable=False, index=True),
    CheckConstraint("role IN ('uploads','files') AND position >= 0", name="valid_position"),
)

saved_files = Table(
    "saved_files",
    metadata,
    Column("saved_id", Text, ForeignKey("saved_items.id", ondelete="CASCADE"), primary_key=True),
    Column("file_id", Text, ForeignKey("files.id"), primary_key=True, index=True),
)

archive_settings = Table(
    "archive_settings",
    metadata,
    Column("provider", Text, primary_key=True),
    Column("mode", Text, nullable=False),
    Column("since", Text, nullable=False),
    CheckConstraint("mode IN ('on_demand','new','all')", name="known_mode"),
)

# One job per original message. A bounded IMAP preview may not yet list its MIME parts.
archive_mail_history = Table(
    "archive_mail_history",
    metadata,
    Column("provider", Text, primary_key=True),
    Column("folder", Text, primary_key=True),
    Column("account", Text, nullable=False),
    Column("uid_validity", Integer, nullable=False),
    Column("next_uid", Integer, nullable=False),
)

archive_items = Table(
    "archive_items",
    metadata,
    Column("record_id", Text, primary_key=True),
    Column("provider", Text, nullable=False),
    Column("received_at", Text, nullable=False),
    Column("state", Text, nullable=False, server_default="pending"),
    CheckConstraint("state IN ('pending','complete','gap')", name="known_state"),
    Index("archive_queue", "provider", "state", "received_at"),
)

attachment_files = Table(
    "attachment_files",
    metadata,
    Column(
        "record_id",
        Text,
        ForeignKey("archive_items.record_id", ondelete="CASCADE"),
        primary_key=True,
    ),
    Column("part", Integer, primary_key=True),
    Column("file_id", Text, ForeignKey("files.id"), nullable=False, index=True),
)

# Physical deletion happens after the owning transaction commits, never during rollback.
file_garbage = Table("file_garbage", metadata, Column("sha256", Text, primary_key=True))


def now() -> str:
    return datetime.now(UTC).isoformat()


def add(
    conn: Connection,
    *,
    digest: str,
    size: int,
    name: str,
    mime: str,
    role: str,
    path: str | None = None,
) -> str:
    key = str(uuid4())
    conn.execute(
        """INSERT INTO files(id,sha256,bytes,name,mime,workspace_path,role,created_at)
           VALUES(?,?,?,?,?,?,?,?)""",
        (key, digest, size, name, mime, path, role, now()),
    )
    return key


def link_turn(conn: Connection, turn_id: str, result: dict) -> None:
    for role in ("uploads", "files"):
        for index, item in enumerate(result.get(role, ())):
            conn.execute(
                """INSERT INTO turn_files(turn_id, role, position, file_id)
                   SELECT ?, ?, ?, id FROM files WHERE id=?
                   ON CONFLICT(turn_id, role, position) DO UPDATE SET file_id=excluded.file_id""",
                (turn_id, role, index, item.get("id")),
            )


def link_saved(conn: Connection, saved_id: str, origin_id: str | None) -> None:
    if origin_id:
        # A deliberately saved item pins an existing, verified workspace download
        # even in on-demand mode. Saving never initiates a network request.
        row = conn.execute(
            """SELECT json_extract(meta,'$.media') FROM messages
               JOIN archive_items ON record_id=id WHERE id=? AND state!='complete'
               AND json_extract(meta,'$.media.path') IS NOT NULL""",
            (origin_id,),
        ).fetchone()
        if row:
            from parallax import archive, mailbox

            media = json.loads(row[0])
            home = Path(conn.execute("PRAGMA database_list").fetchone()[2]).parent
            try:
                data = archive.cached(home, media)
            except mailbox.MailError:
                finish(conn, origin_id, gap=True)
            else:
                attach(conn, home, origin_id, 0, data=data, name=media["name"], mime=media["mime"])
                finish(conn, origin_id)
        conn.execute(
            """INSERT OR IGNORE INTO saved_files(saved_id, file_id)
               SELECT ?, file_id FROM turn_files WHERE turn_id=?
               UNION ALL SELECT ?, file_id FROM attachment_files WHERE record_id=?""",
            (saved_id, origin_id, saved_id, origin_id),
        )


def discard(conn: Connection, keys: Iterable[str]) -> None:
    for key in keys:
        row = conn.execute(
            """DELETE FROM files WHERE id=? AND role!='published'
               AND NOT EXISTS(SELECT 1 FROM turn_files WHERE file_id=files.id)
               AND NOT EXISTS(SELECT 1 FROM saved_files WHERE file_id=files.id)
               AND NOT EXISTS(SELECT 1 FROM attachment_files WHERE file_id=files.id)
               RETURNING sha256""",
            (key,),
        ).fetchone()
        if row:
            conn.execute("INSERT OR IGNORE INTO file_garbage(sha256) VALUES(?)", (row[0],))


def unlink(conn: Connection, kind: str, key: str) -> None:
    """Detach one owner. The same bytes may still be pinned by a saved item."""
    if kind in ("message", "mail"):
        rows = conn.execute(
            "SELECT file_id FROM attachment_files WHERE record_id=?", (key,)
        ).fetchall()
        conn.execute("DELETE FROM archive_items WHERE record_id=?", (key,))
    elif kind == "turn":
        rows = conn.execute(
            "DELETE FROM turn_files WHERE turn_id=? RETURNING file_id", (key,)
        ).fetchall()
    elif kind == "saved":
        rows = conn.execute(
            "DELETE FROM saved_files WHERE saved_id=? RETURNING file_id", (key,)
        ).fetchall()
    else:
        return
    discard(conn, (r[0] for r in rows))


def forget(conn: Connection, provider: str) -> None:
    rows = conn.execute(
        """SELECT file_id FROM attachment_files JOIN archive_items USING(record_id)
           WHERE provider=?""",
        (provider,),
    ).fetchall()
    conn.execute("DELETE FROM archive_mail_history WHERE provider=?", (provider,))
    conn.execute("DELETE FROM archive_settings WHERE provider=?", (provider,))
    conn.execute("DELETE FROM archive_items WHERE provider=?", (provider,))
    discard(conn, (r[0] for r in rows))


def index_record(conn: Connection, row: dict) -> None:
    """Register only metadata. The account policy decides whether to fetch any bytes."""
    meta = row.get("meta") or {}
    if row["kind"] == "mail":
        provider = meta.get("provider")
        if not provider or meta.get("isDraft") or not (meta.get("files") or meta.get("truncated")):
            return
    elif row["kind"] == "message" and meta.get("media"):
        provider = row["source"].lower()
    else:
        return
    if meta.get("blocked") or meta.get("ephemeral") or meta.get("viewOnce"):
        return
    conn.execute(
        """INSERT INTO archive_items(record_id,provider,received_at) VALUES(?,?,?)
           ON CONFLICT(record_id) DO NOTHING""",
        (row["id"], provider, meta.get("received") or row["date"]),
    )
    if meta.get("media", {}).get("path"):
        recovered(conn, row["id"])


def mode(conn: Connection, provider: str) -> str:
    row = conn.execute("SELECT mode FROM archive_settings WHERE provider=?", (provider,)).fetchone()
    return row[0] if row else "on_demand"


def configure(conn: Connection, provider: str, choice: str) -> None:
    # Re-saving "new" must not silently advance the cutoff past pending arrivals.
    if mode(conn, provider) == choice:
        return
    conn.execute(
        """INSERT INTO archive_settings(provider,mode,since) VALUES (?,?,?)
           ON CONFLICT(provider) DO UPDATE SET mode=excluded.mode, since=excluded.since""",
        (provider, choice, now()),
    )
    if choice == "all":
        conn.execute(
            "UPDATE archive_items SET state='pending' WHERE provider=? AND state='gap'", (provider,)
        )


def enabled(conn: Connection, provider: str, received: str) -> bool:
    return (
        conn.execute(
            """SELECT 1 FROM archive_settings WHERE provider=?
           AND (mode='all' OR (mode='new' AND since<=?))""",
            (provider, received),
        ).fetchone()
        is not None
    )


def report(conn: Connection, provider: str) -> dict:
    count, size = conn.execute(
        """SELECT coalesce(sum(copies),0),coalesce(sum(bytes),0) FROM (
            SELECT f.sha256,f.bytes,count(*) AS copies FROM archive_items a
            JOIN attachment_files l USING(record_id) JOIN files f ON f.id=l.file_id
            WHERE a.provider=? GROUP BY f.sha256,f.bytes)""",
        (provider,),
    ).fetchone()
    remaining = dict(
        conn.execute(
            """SELECT state,count(*) FROM archive_items JOIN archive_settings USING(provider)
           WHERE provider=? AND state IN ('pending','gap')
           AND (mode='all' OR (mode='new' AND received_at>=since)) GROUP BY state""",
            (provider,),
        )
    )
    return {
        "provider": provider,
        "mode": mode(conn, provider),
        "files": count,
        "bytes": size,
        "pending": remaining.get("pending", 0),
        "gaps": remaining.get("gap", 0),
    }


def pending(conn: Connection, provider: str, *, historical_telegram=False, limit=10) -> list[str]:
    # Telegram history must use the existing authenticated watcher. The generic
    # worker can archive a cached download, but cannot open another session.
    extra = ""
    if provider == "telegram":
        extra = """AND EXISTS (SELECT 1 FROM messages WHERE id=record_id
                  AND json_extract(meta,'$.media.path') IS """
        extra += "NULL)" if historical_telegram else "NOT NULL)"
    return [
        row[0]
        for row in conn.execute(
            """SELECT record_id FROM archive_items JOIN archive_settings USING(provider)
           WHERE provider=? AND state='pending' AND (mode='all' OR (mode='new' AND received_at>=since)) """
            + extra
            + " ORDER BY received_at DESC LIMIT ?",
            (provider, limit),
        )
    ]


def finish(conn: Connection, key: str, *, gap=False) -> None:
    conn.execute(
        "UPDATE archive_items SET state=? WHERE record_id=? AND state='pending'",
        ("gap" if gap else "complete", key),
    )


def attach(
    conn: Connection, home, key: str, part: int, *, data: bytes, name: str, mime: str
) -> str:
    from parallax import tools_files

    existing = conn.execute(
        "SELECT file_id FROM attachment_files WHERE record_id=? AND part=?",
        (key, part),
    ).fetchone()
    if existing:
        return existing[0]
    digest = tools_files.store(home, data)
    file_id = add(conn, digest=digest, size=len(data), name=name, mime=mime, role="attachment")
    conn.execute(
        "INSERT INTO attachment_files(record_id,part,file_id) VALUES(?,?,?)", (key, part, file_id)
    )
    conn.execute(
        """INSERT OR IGNORE INTO saved_files(saved_id,file_id)
           SELECT id,? FROM saved_items WHERE json_extract(snapshot,'$.meta.origin')=?""",
        (file_id, key),
    )
    return file_id


def linked(conn: Connection, key: str) -> list[dict]:
    return [
        dict(row)
        for row in conn.execute(
            """SELECT id,name,mime,bytes FROM files WHERE id IN (
            SELECT file_id FROM attachment_files WHERE record_id=?
            UNION SELECT file_id FROM turn_files WHERE turn_id=?
            UNION SELECT file_id FROM saved_files WHERE saved_id=?
        ) ORDER BY created_at""",
            (key, key, key),
        )
    ]


def find(conn: Connection, key: str):
    return conn.execute("SELECT * FROM files WHERE id=?", (key,)).fetchone()


def workspace_uploads(conn: Connection, thread: str) -> list[str]:
    return [
        path
        for (path,) in conn.execute(
            """SELECT f.workspace_path FROM turns t JOIN turn_files tf ON tf.turn_id=t.id
           JOIN files f ON f.id=tf.file_id WHERE t.thread=? AND tf.role='uploads'""",
            (thread,),
        )
        if path
    ]


def current(conn: Connection, provider: str, row: dict) -> bool:
    """A download must not restore a deletion, overwrite an edit or cross an account switch."""
    table = "messages" if row["kind"] == "message" else "mail"
    found = conn.execute(
        f"""SELECT meta FROM {table} JOIN archive_items ON record_id=id
            WHERE id=? AND archive_items.provider=? AND state='pending'""",
        (row["id"], provider),
    ).fetchone()
    return bool(found and json.loads(found[0]) == row["meta"])


def recovered(conn: Connection, key: str) -> None:
    """A later history delivery can make a previously unavailable file retrievable."""
    conn.execute(
        "UPDATE archive_items SET state='pending' WHERE record_id=? AND state='gap'", (key,)
    )
