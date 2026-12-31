"""Article content, reader choices and private provenance have independent lifetimes."""

import json
from sqlite3 import Connection

from pydantic import BaseModel, ConfigDict, Field


class ArticleContent(BaseModel):
    # Each reader validates its own category-specific document when it is produced.
    model_config = ConfigDict(extra="allow")
    discovery: dict | None = None
    updates: list[dict] = Field(default_factory=list)


def store(conn: Connection, row: dict, *, insert_only: bool = False) -> None:
    meta = dict(row["meta"])
    state = meta.pop("state", "new")
    values = [
        meta.pop("link", None),
        meta.pop("category", None),
        meta.pop("reading", "unread"),
        meta.pop("loved", False),
        state == "dismissed",
        meta.pop("priority", None),
    ]
    content = ArticleContent.model_validate(meta)
    origins = (content.discovery or {}).pop("origins", [])
    conflict = (
        "DO NOTHING"
        if insert_only
        else """DO UPDATE SET
        title=excluded.title,body=excluded.body,date=excluded.date,source=excluded.source,
        url=excluded.url,category=excluded.category,reading_status=excluded.reading_status,
        loved=excluded.loved,dismissed=excluded.dismissed,priority=excluded.priority,content=excluded.content"""
    )
    written = conn.execute(
        f"""INSERT INTO discoveries(id,title,body,date,source,url,category,reading_status,loved,dismissed,priority,content)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) {conflict}""",
        (
            row["id"],
            row["title"],
            row["body"],
            row["date"],
            row["source"],
            *values,
            content.model_dump_json(exclude_unset=True),
        ),
    )
    if not written.rowcount:
        return
    conn.execute("DELETE FROM discovery_origins WHERE discovery_id=?", (row["id"],))
    conn.executemany(
        "INSERT INTO discovery_origins(discovery_id,origin_id,position) VALUES(?,?,?)",
        [(row["id"], origin, i) for i, origin in enumerate(dict.fromkeys(origins))],
    )
    if state == "saved":
        save(conn, row["id"], row["date"])


def save(conn: Connection, key: str, when: str):
    from parallax.mail import identifier

    conn.execute(
        """INSERT INTO saved_items(id,saved_at,discovery_id)
                    VALUES(?,?,?) ON CONFLICT(discovery_id) DO NOTHING""",
        (identifier("saved", key), when, key),
    )


def articles(conn: Connection, origins: list[str] | None):
    return conn.execute(
        """SELECT i.* FROM discovery_items i JOIN discoveries d ON d.id=i.id
           WHERE NOT d.dismissed AND (? IS NULL OR EXISTS (
               SELECT 1 FROM discovery_origins o WHERE o.discovery_id=d.id
               AND o.origin_id IN (SELECT value FROM json_each(?))))
           ORDER BY d.date DESC""",
        (None if origins is None else 1, json.dumps(origins)),
    )


def respond(conn: Connection, key: str, action: str, *, when: str) -> bool:
    """Change the reader's choice without rewriting an article or its origins."""
    conn.execute("BEGIN IMMEDIATE")
    if action == "saved":
        if not conn.execute("SELECT 1 FROM discoveries WHERE id=?", (key,)).fetchone():
            return False
        conn.execute("UPDATE discoveries SET dismissed=0 WHERE id=?", (key,))
        save(conn, key, when)
        return True
    if action in ("love", "unlove"):
        changed = conn.execute(
            """UPDATE discoveries SET loved=? WHERE id=? AND NOT dismissed
               AND NOT coalesce(json_extract(content,'$.restricted'),0)""",
            (action == "love", key),
        )
    elif action == "dismissed":
        changed = conn.execute(
            """UPDATE discoveries SET dismissed=1 WHERE id=?
               AND NOT EXISTS (SELECT 1 FROM saved_items WHERE discovery_id=?)""",
            (key, key),
        )
    elif action in ("read", "unread", "later", "hidden"):
        changed = conn.execute("UPDATE discoveries SET reading_status=? WHERE id=?", (action, key))
    else:
        raise ValueError("Unknown reading action")
    return bool(changed.rowcount)
