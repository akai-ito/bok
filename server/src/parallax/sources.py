"""Explicit ingestion only. Only live changes enter the opt-in context worker."""

import asyncio
import json
import logging
from datetime import UTC, datetime

from . import mailbox
from .mail import agenda, identifier
from .store import Store


def record(service, channel, mid, at, title, text, mine):
    return {
        "id": identifier(service, channel, mid),
        "title": title or service,
        "body": text[:16000],
        "date": at.astimezone(UTC).isoformat(),
        "kind": "message",
        "source": service,
        "meta": {"chat": identifier(service, channel), "outgoing": bool(mine), "restricted": True},
    }


async def read_telegram(db, watch=False):
    from telethon import events

    from .pair import telegram

    client = telegram()

    async def receive(event):
        msg = event.message
        if not msg.message or msg.ttl_period or event.chat_id is None:
            return
        chat = await event.get_chat()
        title = getattr(chat, "title", None) or getattr(chat, "first_name", None) or "Telegram"
        row = record("Telegram", event.chat_id, msg.id, msg.date, title, msg.message, msg.out)
        if msg.sender_id is not None:
            row["meta"]["speaker"] = identifier("telegram-speaker", msg.sender_id)
        if msg.reply_to_msg_id:
            row["meta"]["reply"] = identifier("Telegram", event.chat_id, msg.reply_to_msg_id)
        db.put([row], live=True)
        db.status("Telegram", 1, "Receiving")

    async def deleted(event):
        if event.chat_id is not None:
            with db.db() as conn:
                conn.executemany(
                    "DELETE FROM records WHERE kind='message' AND source='Telegram' AND id=?",
                    [(identifier("Telegram", event.chat_id, i),) for i in event.deleted_ids],
                )

    if watch:
        client.add_event_handler(receive, events.NewMessage())
        client.add_event_handler(receive, events.MessageEdited())
        client.add_event_handler(deleted, events.MessageDeleted())
    try:
        await client.connect()
        if not await client.is_user_authorized():
            raise PermissionError("Pair Telegram first.")
        count = 0
        async for dialog in client.iter_dialogs(ignore_migrated=True):
            rows = []
            async for m in client.iter_messages(dialog.entity, limit=25):
                if m.message and not m.ttl_period:
                    rows.append(
                        record("Telegram", dialog.id, m.id, m.date, dialog.name, m.message, m.out)
                    )
            db.put(rows, insert_only=True)
            count += len(rows)
        db.status("Telegram", count, "Receiving" if watch else "Recent text per chat")
        if watch:
            await client.run_until_disconnected()
            raise ConnectionError("Telegram disconnected.")
    finally:
        await client.disconnect()


def wa_text(content):
    return content.conversation or content.extendedTextMessage.text


def wa_item(channel, mid, ts, name, message, mine):
    text = wa_text(message)
    if not (mid and channel and text and ts):
        return None
    when = datetime.fromtimestamp(ts / 1000 if ts > 10**11 else ts, UTC)
    return record("WhatsApp", channel, mid, when, name or channel.partition("@")[0], text, mine)


def history_messages(event):
    for chat in event.Data.conversations:
        if chat.ephemeralExpiration:
            continue
        for wrapper in chat.messages:
            m = wrapper.message
            if m.ephemeralDuration:
                continue
            row = wa_item(
                chat.ID,
                m.key.ID,
                m.messageTimestamp,
                chat.name or m.pushName,
                m.message,
                m.key.fromMe,
            )
            if row:
                yield row


def live_message(event):
    if event.IsViewOnce or event.IsViewOnceV2 or event.IsViewOnceV2Extension or event.IsEphemeral:
        return None
    info = event.Info
    source = info.MessageSource
    jid = source.Chat.User + "@" + source.Chat.Server
    row = wa_item(jid, info.ID, info.Timestamp, info.Pushname, event.Message, source.IsFromMe)
    if row:
        if source.Sender.User:
            row["meta"]["speaker"] = identifier("wa-speaker", source.Sender.User)
        context = event.Message.extendedTextMessage.contextInfo
        if context.stanzaID:
            row["meta"]["reply"] = identifier("WhatsApp", jid, context.stanzaID)
    return row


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
        rows = list(history_messages(event))
        if rows:
            db.put(rows, insert_only=True)
            count += len(rows)

    @client.event(MessageEv)
    async def incoming(_, event):
        nonlocal count
        row = live_message(event)
        if row:
            db.put([row], live=True)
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
