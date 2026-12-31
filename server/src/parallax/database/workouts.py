"""Local training logs with idempotent submission from the phone."""

from datetime import date
from sqlite3 import Connection

from .library import LibraryItem, unpack, write


def between(conn: Connection, *, start: date, end: date) -> list[LibraryItem]:
    rows = conn.execute(
        "SELECT * FROM workouts WHERE date>=? AND date<? ORDER BY date, id",
        (start.isoformat(), end.isoformat()),
    )
    return [unpack(row) for row in rows]


def record(conn: Connection, workout: LibraryItem) -> bool:
    conn.execute("BEGIN IMMEDIATE")
    prior = conn.execute("SELECT * FROM library WHERE id=?", (workout["id"],)).fetchone()
    if prior:
        return unpack(prior) == workout
    write(conn, workout, insert_only=True)
    return True
