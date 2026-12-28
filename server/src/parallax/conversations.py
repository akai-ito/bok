"""Read-only conversation views over synced messages. No additional message store."""

from collections import defaultdict
from typing import Literal

from fastapi import HTTPException, Query, Response

from . import chat_images, chat_unread, tools
from .sources import international_phone

Source = Literal["", "WhatsApp", "Telegram"]


def directory(db, source, *, unread_only=False):
    # Walk the existing message_context index. Fetch bodies only for the latest
    # message of each chat, including when that message was sent by the owner.
    with db.db() as conn:
        unread = chat_unread.current(conn)
        if unread_only and not unread:
            return
        hidden = {
            key.removeprefix(chat_unread.HIDDEN_TELEGRAM)
            for (key,) in conn.execute(
                "SELECT key FROM preferences WHERE key GLOB ?", (chat_unread.HIDDEN_TELEGRAM + "*",)
            )
        }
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

    # Exclude archived deleted accounts before pairing direct chats across services.
    latest = [item for item in latest if item["meta"]["chat"] not in hidden]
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
        counts = [unread[c] for c in chats if c in unread]
        if unread_only and not counts:
            continue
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
            "selfChat": bool(meta.get("self_chat")),
            "unread": sum(counts) if counts else None,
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
            "speaker": "You"
            if meta["outgoing"] or meta.get("self_chat")
            else meta.get("contact_name") or meta.get("speaker"),
        }


def group_senders(db, key):
    """People evidenced by synced messages, never a claim of current membership."""
    with db.db() as conn:
        rows = conn.execute(
            """SELECT json_extract(meta,'$.participant'),json_extract(meta,'$.sender_phone'),
                      json_extract(meta,'$.contact_name'),json_extract(meta,'$.speaker'),
                      json_extract(meta,'$.outgoing')
                 FROM records WHERE kind='message' AND source IN ('WhatsApp','Telegram')
                 AND json_extract(meta,'$.chat')=? AND json_extract(meta,'$.group')=1
                 ORDER BY date DESC,rowid DESC""",
            (key,),
        ).fetchall()
    if not rows:
        raise HTTPException(404)
    senders = {}
    aliases = set()
    for participant, phone, name, speaker, mine in rows:
        if mine:
            continue
        phone = international_phone(phone)
        if not (identity := participant or phone):
            if name or speaker:
                aliases.add(name or speaker)
            continue
        person = senders.setdefault(identity, {"id": identity})
        if phone:
            person.setdefault("phone", phone)
        if name or speaker:
            person.setdefault("name", name or speaker)
    people = [p for p in senders.values() if p.get("name") or p.get("phone")]
    return {
        "people": people,
        "names": sorted(aliases.difference(p.get("name") for p in people)),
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

    @app.get("/v1/conversations/unread")
    def unread():
        return {"chats": sum(1 for _ in directory(db, "", unread_only=True))}

    @app.get("/v1/conversations/{key}/senders")
    def senders(key: str):
        return group_senders(db, key)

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
