"""Only a local draft is editable. The Mail composer can acknowledge the same item twice."""

from sqlite3 import Connection

from .library import LibraryItem, unpack


def edit(conn: Connection, key: str, *, title: str, body: str, when: str) -> LibraryItem | None:
    row = conn.execute(
        """UPDATE drafts SET title=?, body=?, date=?
           WHERE id=? AND kind='draft' RETURNING *""",
        (title, body, when, key),
    ).fetchone()
    return unpack(row) if row else None


def queued(conn: Connection, key: str) -> LibraryItem | None:
    row = conn.execute(
        """UPDATE drafts SET kind='queued',source='Queued in Mail'
           WHERE id=? AND kind IN ('draft','queued') RETURNING *""",
        (key,),
    ).fetchone()
    return unpack(row) if row else None
