"""Explicit ingestion only. Only live changes enter the opt-in context worker."""

import asyncio
import json
import logging
from datetime import UTC, datetime, timedelta

from . import mailbox, setup, tools_files
from .mail import agenda, identifier
from .store import Store


def record(service, channel, mid, at, title, text, mine):
    return {
        "id": identifier(service, channel, mid),
        "title": title or service,
        "body": text,
        "date": at.astimezone(UTC).isoformat(),
        "kind": "message",
        "source": service,
        "meta": {"chat": identifier(service, channel), "outgoing": bool(mine), "restricted": True},
    }


MEDIA_LIMIT = 50 * 1024**2


def history_cutoff(choice):
    if choice == "all":
        return datetime.min.replace(tzinfo=UTC)
    if choice == "none":
        return datetime.max.replace(tzinfo=UTC)
    return datetime.now(UTC) - timedelta(days=int(choice))


def media(name, mime, size):
    return {
        "name": name or "attachment",
        "mime": mime or "application/octet-stream",
        "bytes": size,
        "status": "Historical attachment, metadata only",
    }


async def download(home, row, fetch):
    item = row["meta"].get("media")
    if not item:
        return
    if not item["bytes"] or item["bytes"] > MEDIA_LIMIT:
        item["status"] = "Not downloaded. Unknown size or exceeds 50 MiB."
        return
    try:
        async with asyncio.timeout(90):
            data = await fetch()
            if not data or len(data) > MEDIA_LIMIT:
                raise ValueError
            row["meta"]["media"] = await asyncio.to_thread(
                tools_files.export, home, data, item["name"], item["mime"]
            )
        if item["mime"].split(";")[0].lower() == "text/calendar" or item["name"].lower().endswith(
            ".ics"
        ):
            row["meta"]["invitation"] = True
            row["body"] += "\n" + data[:16000].decode("utf-8", errors="replace")
    except Exception as exc:  # noqa: BLE001 - retain the caption and report unavailable media
        item["status"] = "Download failed · " + type(exc).__name__


def store_message(db, row):
    previous = db.get(row["id"])
    db.put([row], live=True)
    if previous:
        path = previous["meta"].get("media", {}).get("path")
        if path and path != row["meta"].get("media", {}).get("path"):
            tools_files.remove_export(db.path.parent, path)


def expires(msg):
    return msg.ttl_period or getattr(msg.media, "ttl_seconds", None)


def telegram_row(msg, channel, title):
    from telethon import types, utils

    if expires(msg) or msg.date is None:
        return None
    attachment = None
    if isinstance(msg.media, (types.MessageMediaPhoto, types.MessageMediaDocument)) and msg.file:
        mime = msg.file.mime_type or "application/octet-stream"
        if not mime.startswith(("audio/", "video/")) and not msg.sticker:
            attachment = media(
                msg.file.name or ("image" if mime.startswith("image/") else "document"),
                mime,
                msg.file.size,
            )
    text = msg.message or ""
    if attachment:
        text = (text + "\n[" + attachment["name"] + "]").strip()
    if not text:
        return None
    row = record("Telegram", channel, msg.id, msg.date, title, text, msg.out)
    meta = row["meta"]
    if attachment:
        meta["media"] = attachment
    name = "me" if msg.out else utils.get_display_name(msg.sender)
    if name:
        meta["speaker"] = name
    if msg.reply_to_msg_id:
        meta["reply"] = identifier("Telegram", channel, msg.reply_to_msg_id)
        if quote := getattr(msg.reply_to, "quote_text", None):
            meta["quote"] = quote[:4000]
    return row


async def import_dialog(db, client, dialog, cutoff, choice):
    # After a complete scan, read only newer history on reconnect. Live updates win races.
    key = "telegram.history." + identifier(dialog.id)
    with db.db() as conn:
        saved = conn.execute("SELECT value FROM preferences WHERE key=?", (key,)).fetchone()
    last = 0
    if saved:
        previous, watermark = json.loads(saved[0])
        if previous == choice:
            last = watermark
    rows = []
    count = 0
    newest = last
    async for msg in client.iter_messages(dialog.entity, limit=None, min_id=last):
        if msg.date and msg.date < cutoff:
            break
        newest = max(newest, msg.id)
        row = telegram_row(msg, dialog.id, dialog.name)
        if row:
            if dialog.is_user and dialog.name:
                row["meta"].setdefault("speaker", dialog.name)
            rows.append(row)
            count += 1
            if len(rows) >= 200:
                db.put(rows, insert_only=True)
                rows = []
    if rows:
        db.put(rows, insert_only=True)
    with db.db() as conn:
        conn.execute(
            "INSERT OR REPLACE INTO preferences VALUES(?,?)", (key, json.dumps([choice, newest]))
        )
    return count


async def read_telegram(db, watch=False):
    from telethon import errors, events, utils

    from .pair import telegram

    home = db.path.parent
    client = telegram()
    ready = False
    count = 0

    async def receive(event):
        nonlocal count
        msg = event.message
        if expires(msg) or event.chat_id is None:
            return
        chat = await event.get_chat()
        row = telegram_row(msg, event.chat_id, utils.get_display_name(chat))
        if not row:
            return
        meta = row["meta"]
        if not meta.get("speaker") and msg.sender_id is not None:
            try:
                async with asyncio.timeout(12):
                    name = utils.get_display_name(await msg.get_sender())
                if name:
                    meta["speaker"] = name
            except (errors.RPCError, OSError, ValueError):
                meta["speaker_unavailable"] = True
        if meta.get("reply") and not meta.get("quote") and not db.get(meta["reply"]):
            try:
                async with asyncio.timeout(12):
                    original = await msg.get_reply_message()
                if original and not expires(original) and original.message:
                    meta["quote"] = original.message[:4000]
            except (errors.RPCError, OSError, ValueError):
                meta["quote_unavailable"] = True
        await download(home, row, lambda: msg.download_media(file=bytes))
        store_message(db, row)
        count += 1
        if ready:
            db.status("Telegram", count, "Receiving")

    async def deleted(event):
        if event.chat_id is not None:
            with db.db() as conn:
                for mid in event.deleted_ids:
                    key = identifier("Telegram", event.chat_id, mid)
                    removed = conn.execute(
                        """DELETE FROM records WHERE kind='message' AND source='Telegram'
                                         AND id=? RETURNING json_extract(meta,'$.media.path')""",
                        (key,),
                    ).fetchone()
                    if removed and removed[0]:
                        tools_files.remove_export(home, removed[0])

    if watch:
        client.add_event_handler(receive, events.NewMessage())
        client.add_event_handler(receive, events.MessageEdited())
        client.add_event_handler(deleted, events.MessageDeleted())
    try:
        db.status("Telegram", 0, "Loading history")
        await client.connect()
        if not await client.is_user_authorized():
            raise PermissionError("Pair Telegram first.")
        choice = setup.load(home)["history"]
        if choice != "none":
            cutoff = history_cutoff(choice)
            async for dialog in client.iter_dialogs(ignore_migrated=True):
                loaded = await import_dialog(db, client, dialog, cutoff, choice)
                count += loaded
                db.status("Telegram", count, "Loading history")
        ready = True
        db.status("Telegram", count, "Receiving" if watch else "History imported")
        if watch:
            await client.run_until_disconnected()
            raise ConnectionError("Telegram disconnected.")
    finally:
        await client.disconnect()


def instant(ts):
    return datetime.fromtimestamp(ts / 1000 if ts > 10**11 else ts, UTC)


def wa_content(message):
    if message.HasField("documentWithCaptionMessage"):
        return message.documentWithCaptionMessage.message
    return message


def wa_details(message):
    content = wa_content(message)
    if (
        any(
            content.HasField(key)
            for key in (
                "ephemeralMessage",
                "viewOnceMessage",
                "viewOnceMessageV2",
                "viewOnceMessageV2Extension",
            )
        )
        or content.imageMessage.viewOnce
    ):
        return None
    text = content.conversation or content.extendedTextMessage.text
    context = content.extendedTextMessage.contextInfo
    meta = {}
    for field in ("imageMessage", "documentMessage"):
        if content.HasField(field):
            item = getattr(content, field)
            name = (
                getattr(item, "fileName", "")
                or getattr(item, "title", "")
                or ("image" if field == "imageMessage" else "document")
            )
            context = item.contextInfo
            meta["media"] = media(name, item.mimetype, item.fileLength)
            text = (item.caption + "\n[" + name + "]").strip()
            break
    for field in ("eventMessage", "eventInviteMessage"):
        if content.HasField(field):
            event = getattr(content, field)
            context = event.contextInfo
            meta["invitation"] = True
            details = ["Cancelled invitation" if event.isCanceled else "Invitation"]
            if field == "eventMessage":
                details.extend(
                    [
                        event.name,
                        event.description,
                        event.location.name,
                        event.location.address,
                        event.joinLink,
                    ]
                )
            else:
                details.extend(
                    [event.eventTitle, event.caption, event.locationName, event.callLink]
                )
            if event.startTime:
                details.append("Start " + instant(event.startTime).isoformat())
            if event.endTime:
                details.append("End " + instant(event.endTime).isoformat())
            text = "\n".join(part for part in details if part)
            break
    if context.expiration or context.afterReadDuration or not text:
        return None
    return text, meta, context


def wa_item(channel, mid, ts, name, message, mine, speaker=None):
    details = wa_details(message)
    if not (mid and channel and details and ts):
        return None
    text, meta, context = details
    row = record(
        "WhatsApp", channel, mid, instant(ts), name or channel.partition("@")[0], text, mine
    )
    row["meta"].update(meta)
    if mine or speaker:
        row["meta"]["speaker"] = "me" if mine else speaker
    if context.stanzaID:
        row["meta"]["reply"] = identifier("WhatsApp", channel, context.stanzaID)
        quoted = wa_details(context.quotedMessage)
        if quoted:
            row["meta"]["quote"] = quoted[0][:4000]
    return row


def history_messages(event):
    names = {p.ID: p.pushname for p in event.Data.pushnames if p.pushname}
    for chat in event.Data.conversations:
        if chat.ephemeralExpiration:
            continue
        for wrapper in chat.messages:
            m = wrapper.message
            if m.ephemeralDuration or m.ephemeralExpirationTimestamp:
                continue
            speaker = m.pushName or names.get(m.key.participant or m.participant or chat.ID)
            row = wa_item(
                chat.ID,
                m.key.ID,
                m.messageTimestamp,
                chat.name or speaker,
                m.message,
                m.key.fromMe,
                speaker,
            )
            if row:
                yield row


def live_message(event):
    if event.IsViewOnce or event.IsViewOnceV2 or event.IsViewOnceV2Extension or event.IsEphemeral:
        return None
    info = event.Info
    source = info.MessageSource
    jid = source.Chat.User + "@" + source.Chat.Server
    return wa_item(
        jid, info.ID, info.Timestamp, info.Pushname, event.Message, source.IsFromMe, info.Pushname
    )


async def read_whatsapp(home, db, seconds):
    from neonize.aioze.client import NewAClient
    from neonize.aioze.events import ConnectedEv, HistorySyncEv, LoggedOutEv, MessageEv

    client = NewAClient(str(home / "whatsapp.db"))
    ready = asyncio.Event()
    lost = asyncio.Event()
    count = 0

    @client.event.qr
    async def needs_login(*_):
        lost.set()
        ready.set()

    @client.event(LoggedOutEv)
    async def logout(*_):
        await needs_login()

    @client.event(ConnectedEv)
    async def connected(*_):
        ready.set()

    @client.event(HistorySyncEv)
    async def history(_, event):
        nonlocal count
        cutoff = history_cutoff(setup.load(home)["history"]).isoformat()
        rows = [r for r in history_messages(event) if r["date"] >= cutoff]
        if rows:
            db.put(rows, insert_only=True)
            count += len(rows)

    @client.event(MessageEv)
    async def incoming(_, event):
        nonlocal count
        row = live_message(event)
        if row:
            await download(home, row, lambda: client.download_any(wa_content(event.Message)))
            store_message(db, row)
            count += 1
            db.status("WhatsApp", count, "Receiving")

    task = await client.connect()
    try:
        await asyncio.wait_for(ready.wait(), timeout=45)
        if lost.is_set():
            raise PermissionError("Pair WhatsApp first.")
        db.status("WhatsApp", count, "Receiving")
        monitor = asyncio.create_task(lost.wait())
        try:
            await asyncio.wait(
                [monitor, task], timeout=seconds, return_when=asyncio.FIRST_COMPLETED
            )
        finally:
            monitor.cancel()
            await asyncio.gather(monitor, return_exceptions=True)
        if lost.is_set():
            raise PermissionError("WhatsApp session expired.")
        if task.done():
            task.result()
            raise ConnectionError("Connection ended.")
        db.status("WhatsApp", count, "Delivery window closed")
    finally:
        await client.disconnect()
        if not task.done():
            task.cancel()
        await asyncio.gather(task, return_exceptions=True)


def refresh_calendar(home, db):
    events = agenda(json.loads((home / "icloud.json").read_text()))
    db.put(events, replace_source="Calendar")
    db.status("Calendar", len(events), "Read only")


def sync(home, source, seconds=30):
    logging.disable(logging.INFO)
    db = Store(home)
    if source in mailbox.HOSTS:
        for sent in (False, True):
            mailbox.monitor(home, db, source, sent, once=True)
    elif source == "calendar":
        refresh_calendar(home, db)
    elif source == "telegram":
        asyncio.run(read_telegram(db))
    elif source == "whatsapp":
        asyncio.run(read_whatsapp(home, db, seconds))
    else:
        raise ValueError("Unknown source.")
    for row in db.statuses():
        print(row["source"], row["count"], row["status"])


def watch(home, source):
    """Independent watcher processes, including one per mail folder."""
    import time

    db = Store(home)
    logging.disable(logging.INFO)
    try:
        if source == "whatsapp":
            asyncio.run(read_whatsapp(home, db, None))
        elif source == "telegram":
            asyncio.run(read_telegram(db, watch=True))
        elif source == "calendar":
            while True:
                refresh_calendar(home, db)
                time.sleep(120)
        elif source.removesuffix("-sent") in mailbox.HOSTS:
            mailbox.watch_folder(home, db, source.removesuffix("-sent"), source.endswith("-sent"))
        else:
            raise ValueError("Unknown source.")
    except Exception as exc:  # noqa: BLE001 - redact account errors
        name = {"whatsapp": "WhatsApp", "telegram": "Telegram", "calendar": "Calendar"}.get(source)
        if name:
            db.stopped(name, type(exc).__name__)
        raise SystemExit("Sync stopped · " + type(exc).__name__) from None
