"""Read-only conversation views over synced messages. No additional message store."""

from collections import defaultdict
from typing import Literal

from fastapi import HTTPException, Query, Response

from . import chat_images, tools
from .sources import international_phone

Source = Literal["", "WhatsApp", "Telegram"]


def directory(db, source):
    # Walk the existing message_context index. Fetch bodies only for the latest
    # message of each chat, including when that message was sent by the owner.
    with db.db() as conn:
        latest = [
            db.unpack(row)
            for row in conn.execute(
                """SELECT id,title,substr(body,1,220) AS body,date,source,meta FROM records
                WHERE rowid IN (
                    SELECT rowid FROM (
                        SELECT rowid, row_number() OVER (
                            PARTITION BY source,json_extract(meta,'$.chat')
                            ORDER BY date DESC,rowid DESC
                        ) AS position FROM records
                        WHERE kind='message' AND source IN ('WhatsApp','Telegram')
                            AND (?='' OR source=?) AND json_extract(meta,'$.chat') IS NOT NULL
                    ) WHERE position=1
                ) ORDER BY date DESC,rowid DESC""",
                (source, source),
            )
        ]

    by_number = defaultdict(list)
    for item in latest:
        meta = item["meta"]
        number = international_phone(meta.get("conversation_phone"))
        if number and meta.get("group") is False and not meta.get("self_chat"):
            by_number[number].append(item)

    # A speaker's name or phone on a group message is never a conversation identity.
    pairs = {}
    for candidates in by_number.values():
        if len(candidates) == 2 and candidates[0]["source"] != candidates[1]["source"]:
            first, second = candidates
            pairs[first["id"]] = second
            pairs[second["id"]] = None

    for item in latest:
        if item["id"] in pairs and pairs[item["id"]] is None:
            continue
        meta = item["meta"]
        chats = [meta["chat"]]
        sources = [item["source"]]
        title = item["title"]
        if other := pairs.get(item["id"]):
            chats.append(other["meta"]["chat"])
            sources.append(other["source"])
            if title.startswith("+") or title == item["source"]:
                title = other["title"]
        members = [item, other] if other else [item]
        aliases = {
            name
            for member in members
            for name in (
                member["title"],
                member["meta"].get("contact_name") if not member["meta"].get("group") else None,
                member["meta"].get("conversation_username"),
            )
            if name and name != title
        }
        yield {
            "phone": international_phone(meta.get("conversation_phone"))
            if meta.get("group") is False and not meta.get("self_chat")
            else None,
            "aliases": sorted(aliases),
            "id": ",".join(sorted(chats)),
            "title": title,
            "group": bool(meta.get("group")),
            "sources": sources,
            "date": item["date"],
            "body": item["body"],
            "speaker": "You" if meta["outgoing"] or meta.get("self_chat") else meta.get("speaker"),
        }


def install(app, db):
    @app.get("/v1/messages/{key}/image")
    def image(key: str):
        data = chat_images.message_image(db, key)
        if not data:
            raise HTTPException(404)
        return Response(data, media_type="image/jpeg")

    @app.get("/v1/conversations/{key}/photo")
    def photo(key: str):
        for chat in key.split(",")[:2]:
            if data := chat_images.picture(db, chat):
                return Response(data, media_type="image/jpeg")
        raise HTTPException(404)

    @app.get("/v1/conversations")
    def conversations(source: Source = ""):
        return list(directory(db, source))

    @app.get("/v1/conversations/search")
    def matches(
        q: str = Query(min_length=1, max_length=300),
        source: Source = "",
        offset: int = Query(0, ge=0),
        limit: int = Query(40, ge=1, le=100),
    ):
        rows = []
        for service in [source] if source else ["WhatsApp", "Telegram"]:
            rows.extend(tools.messages(db, service, q, None, None, offset + limit))
        return tools.page(rows, limit, offset, q)

    @app.get("/v1/conversations/{key}")
    def conversation(key: str, before: str = "", limit: int = Query(40, ge=1, le=100)):
        chats = key.split(",")
        if len(chats) > 1 and not any(entry["id"] == key for entry in directory(db, "")):
            raise HTTPException(404, "The conversations are no longer linked.")
        with db.db() as conn:
            where = """kind='message' AND source IN ('WhatsApp','Telegram')
                        AND json_extract(meta,'$.chat') IN (?,?)"""
            values = [chats[0], chats[-1]]
            if before:
                cursor = conn.execute(
                    "SELECT date,rowid FROM records WHERE " + where + " AND id=?",
                    (*values, before),
                ).fetchone()
                if not cursor:
                    raise HTTPException(404)
                where += " AND (date,rowid)<(?,?)"
                values.extend(cursor)
            return [
                db.unpack(row)
                for row in conn.execute(
                    "SELECT * FROM records WHERE "
                    + where
                    + " ORDER BY date DESC,rowid DESC LIMIT ?",
                    (*values, limit),
                )
            ]
