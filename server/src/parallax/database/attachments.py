"""Archived attachment totals and independent history cursors for linked mail folders."""

from sqlite3 import Connection

from . import files, library


def total_bytes(conn: Connection) -> int:
    """A file shared across accounts occupies space only once."""
    return conn.execute(
        """SELECT coalesce(sum(bytes),0) FROM (
            SELECT DISTINCT f.sha256, f.bytes FROM files f
            JOIN attachment_files a ON a.file_id=f.id)"""
    ).fetchone()[0]


def cursor(conn: Connection, provider: str, folder: str):
    return conn.execute(
        """SELECT account,uid_validity,next_uid FROM archive_mail_history
           WHERE provider=? AND folder=?""",
        (provider, folder),
    ).fetchone()


def coverage(conn: Connection, provider: str, folders: list[str]) -> tuple[list[str], int]:
    """Zero means covered. A negative cursor means the folder identity changed."""
    scan = []
    gaps = 0
    if files.mode(conn, provider) == "all":
        for folder in folders:
            row = cursor(conn, provider, folder)
            if not row or row["next_uid"] > 0:
                scan.append(folder)
            elif row["next_uid"] < 0:
                gaps += 1
    return scan, gaps


def checkpoint(
    conn: Connection, cfg: dict, folder: str, validity: int, next_uid: int, rows: list[dict]
) -> None:
    """Index only potential attachment messages. No reviews, read changes or cursor updates."""
    conn.execute("BEGIN IMMEDIATE")
    provider = cfg["provider"]
    if files.mode(conn, provider) != "all":
        return
    for row in rows:
        meta = row["meta"]
        if not meta.get("isDraft") and (meta.get("files") or meta.get("truncated")):
            library.write(conn, row, insert_only=True)
    conn.execute(
        """INSERT INTO archive_mail_history(provider,folder,account,uid_validity,next_uid)
           VALUES(?,?,?,?,?)
           ON CONFLICT(provider,folder) DO UPDATE SET next_uid=excluded.next_uid""",
        (provider, folder, cfg["key"], validity, next_uid),
    )


def mail_part(conn: Connection, key: str, number: int):
    return conn.execute(
        """SELECT f.* FROM attachment_files a JOIN files f ON f.id=a.file_id
           JOIN mail m ON m.id=a.record_id
           WHERE a.record_id=? AND a.part=? AND NOT coalesce(json_extract(m.meta,'$.blocked'),0)
             AND json_extract(m.meta,'$.movedTo') IS NULL""",
        (key, number),
    ).fetchone()
