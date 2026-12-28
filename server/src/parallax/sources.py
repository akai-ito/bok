"""Explicit ingestion only. Only live changes enter the opt-in context worker."""

import asyncio
import errno
import hashlib
import io
import json
import logging
import socket
import sqlite3
from contextlib import closing
from datetime import UTC, datetime, timedelta
from time import monotonic, sleep

import httpx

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


def image_signature(data):
    """A short brightness pattern for finding possible resizes, never proof of identity."""
    from PIL import Image, ImageOps

    try:
        with Image.open(io.BytesIO(data)) as image:
            if image.width * image.height > 32_000_000:
                return None
            small = ImageOps.exif_transpose(image).convert("L").resize((9, 8))
            pixels = small.tobytes()
    except (ValueError, OSError, Image.DecompressionBombError):
        return None
    bits = sum((pixels[i] > pixels[i + 1]) << i for i in range(71) if i % 9 != 8)
    return f"{bits:x}" if bits.bit_count() >= 8 else None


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
        downloaded = row["meta"]["media"]
        downloaded["sha256"] = hashlib.sha256(data).hexdigest()
        if item["mime"].startswith("image/") and (
            signature := await asyncio.to_thread(image_signature, data)
        ):
            downloaded["visual"] = signature
        if item["mime"].split(";")[0].lower() == "text/calendar" or item["name"].lower().endswith(
            ".ics"
        ):
            row["meta"]["invitation"] = True
            row["body"] += "\n" + data[:16000].decode("utf-8", errors="replace")
    except Exception as exc:  # noqa: BLE001 - retain the caption and report unavailable media
        item["status"] = "Download failed · " + type(exc).__name__


def linked_at(db, provider):
    with db.db() as conn:
        entry = conn.execute(
            "SELECT value FROM preferences WHERE key=?", ("history.start." + provider,)
        ).fetchone()
    return datetime.fromisoformat(entry[0]) if entry else None


def store_message(db, row, *, catchup=False):
    previous = db.get(row["id"])
    if previous and catchup:
        # A concurrent live delivery won while this copy downloaded its files.
        if path := row["meta"].get("media", {}).get("path"):
            tools_files.remove_export(db.path.parent, path)
        return
    # Link and background grants can start at different times. A delayed callback
    # before either boundary must not trigger a turn.
    with db.db() as conn:
        starts = conn.execute(
            "SELECT value FROM preferences WHERE key IN ('attention.start',?)",
            ("history.start." + row["source"].lower(),),
        ).fetchall()
    live = all(row["date"] >= r[0] for r in starts if r[0] != "now")
    db.put([row], live=live and (not previous or previous["body"] != row["body"]))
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


async def import_dialog(db, client, dialog, cutoff, choice, linked):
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
            count += 1
            if linked and msg.date >= linked:
                # Replayed history must not replace a newer edit or enqueue a
                # second job when the title or attachment preview has changed.
                if not db.get(row["id"]):
                    await telegram_live(db, msg, row, catchup=True)
                continue
            rows.append(row)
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


async def telegram_live(db, msg, row, *, catchup=False):
    from telethon import errors, utils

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
    await download(db.path.parent, row, lambda: msg.download_media(file=bytes))
    store_message(db, row, catchup=catchup)


async def monitor_connection(db, service, tasks, connected, seconds=None):
    # Quiet conversations need the same liveness signal as busy ones.
    deadline = monotonic() + seconds if seconds is not None else None
    while True:
        delay = min(240, max(0, deadline - monotonic())) if deadline is not None else 240
        done, _ = await asyncio.wait(tasks, timeout=delay, return_when=asyncio.FIRST_COMPLETED)
        if done or (deadline is not None and monotonic() >= deadline):
            return
        if not connected():
            raise ConnectionError(f"{service} disconnected.")
        with db.db() as conn:
            conn.execute(
                "UPDATE sync SET last=? WHERE source=? AND status='Receiving'",
                (datetime.now(UTC).isoformat(), service),
            )


async def read_telegram(db, watch=False):
    from telethon import errors, events, utils

    from .pair import telegram

    home = db.path.parent
    client = telegram()
    ready = False
    count = 0
    linked = linked_at(db, "telegram")
    choice = setup.load(home)["history"]

    async def receive(event):
        nonlocal count
        msg = event.message
        if expires(msg) or event.chat_id is None:
            return
        chat = await event.get_chat()
        row = telegram_row(msg, event.chat_id, utils.get_display_name(chat))
        if not row:
            return
        if linked and msg.date < linked:
            if msg.date >= history_cutoff(choice):
                db.put([row], insert_only=True)
            return
        await telegram_live(db, msg, row)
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
        if choice != "none" or linked:
            cutoff = history_cutoff(choice)
            if linked:
                cutoff = min(cutoff, linked)
            async for dialog in client.iter_dialogs(ignore_migrated=True):
                loaded = await import_dialog(db, client, dialog, cutoff, choice, linked)
                count += loaded
                db.status("Telegram", count, "Loading history")
        ready = True
        db.status("Telegram", count, "Receiving" if watch else "History imported")
        if watch:
            listener = asyncio.ensure_future(client.run_until_disconnected())
            try:
                await monitor_connection(db, "Telegram", [listener], lambda: client.is_connected())
                await listener
            finally:
                listener.cancel()
                await asyncio.gather(listener, return_exceptions=True)
            raise ConnectionError("Telegram disconnected.")
    except (errors.ServerError, errors.TimedOutError) as error:
        raise ConnectionError("Telegram unavailable.") from error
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
            if len(item.fileSHA256) == 32:
                meta["media"]["sha256"] = item.fileSHA256.hex()
            if (
                field == "imageMessage"
                and item.JPEGThumbnail
                and (pattern := image_signature(item.JPEGThumbnail))
            ):
                meta["media"]["visual"] = pattern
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
    row["meta"]["group"] = channel.endswith("@g.us")
    if mine or speaker:
        row["meta"]["speaker"] = "me" if mine else speaker
    if context.stanzaID:
        row["meta"]["reply"] = identifier("WhatsApp", channel, context.stanzaID)
        quoted = wa_details(context.quotedMessage)
        if quoted:
            row["meta"]["quote"] = quoted[0][:4000]
    return row


def history_messages(event):
    for row, _ in history_entries(event):
        yield row


def history_entries(event):
    names = {p.ID: p.pushname for p in event.Data.pushnames if p.pushname}
    for chat in event.Data.conversations:
        if chat.ephemeralExpiration:
            continue
        for wrapper in chat.messages:
            m = wrapper.message
            if m.ephemeralDuration or m.ephemeralExpirationTimestamp:
                continue
            participant = m.key.participant or m.participant
            if not participant and not chat.ID.endswith("@g.us"):
                participant = chat.ID
            speaker = m.pushName or names.get(participant)
            row = wa_item(
                chat.ID,
                m.key.ID,
                m.messageTimestamp,
                chat.name
                or names.get(chat.ID)
                or (speaker if not m.key.fromMe and not chat.ID.endswith("@g.us") else None),
                m.message,
                m.key.fromMe,
                speaker,
            )
            if row:
                if participant and not m.key.fromMe:
                    row["meta"]["participant"] = identifier("WhatsApp", participant)
                yield row, m.message


def wa_directory(home):
    """Read only display and routing fields from the linked device's local address book."""
    path = home / "whatsapp.db"
    names, own = {}, set()
    if path.is_file():
        with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as conn:
            for number, lid in conn.execute("SELECT jid,lid FROM whatsmeow_device"):
                for address in (number, lid):
                    if address:
                        user, _, server = address.partition("@")
                        own.add(identifier("WhatsApp", user.partition(":")[0] + "@" + server))
            for jid, saved, profile, business in conn.execute(
                "SELECT their_jid,full_name,push_name,business_name FROM whatsmeow_contacts"
            ):
                names[identifier("WhatsApp", jid)] = (saved, profile or business)
            for lid, phone in conn.execute("SELECT lid,pn FROM whatsmeow_lid_map"):
                key = identifier("WhatsApp", lid + "@lid")
                number = identifier("WhatsApp", phone + "@s.whatsapp.net")
                saved, profile = names.get(number, (None, None))
                alias, display = names.get(key, (None, None))
                names[key] = (saved or alias, display or profile)
                names[number] = (saved or alias, profile or display)
    return names, own


def identify_whatsapp(row, directory):
    names, own = directory
    meta = row["meta"]
    chat = meta["chat"]
    saved, display = names.get(chat, (None, None))
    if chat in own:
        meta["self_chat"] = True
        row["title"] = "Message yourself"
    elif chat in names and not meta.get("group"):
        row["title"] = saved or display or row["title"]
        meta["group"] = False
    if meta["outgoing"]:
        meta["speaker"] = "me"
        return
    sender = meta.get("participant") or (chat if chat in names and not meta.get("group") else None)
    saved, display = names.get(sender, (None, None))
    name = meta.get("speaker") or display or saved
    if name:
        meta["speaker"] = name
    if saved and name != saved:
        meta["contact_name"] = saved
    else:
        meta.pop("contact_name", None)


def refresh_whatsapp(db):
    """Repair names on older imports without replaying history or replacing a newer message."""
    home = db.path.parent
    directory = wa_directory(home)
    if not directory[0]:
        return directory
    # Older imports lost the sender. Match the exact chat and message ID on the paired
    # device. Only the routing columns are needed, no message content or key material.
    with closing(
        sqlite3.connect((home / "whatsapp.db").resolve().as_uri() + "?mode=ro", uri=True)
    ) as device:
        senders = {
            identifier("WhatsApp", chat, mid): identifier("WhatsApp", sender)
            for chat, mid, sender in device.execute(
                "SELECT chat_jid,message_id,sender_jid FROM whatsmeow_message_secrets WHERE chat_jid LIKE '%@g.us'"
            )
        }
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        rows = conn.execute("""SELECT * FROM records WHERE source='WhatsApp' AND kind='message'
            AND id NOT IN (SELECT record FROM attention WHERE status IN ('pending','working'))""")
        for current in rows:
            row = db.unpack(current)
            meta = row["meta"]
            if sender := senders.get(row["id"]):
                meta["group"] = True
                if not meta["outgoing"]:
                    meta["participant"] = sender
            identify_whatsapp(row, directory)
            if row["title"] != current["title"] or meta != json.loads(current["meta"]):
                conn.execute(
                    "UPDATE records SET title=?,meta=? WHERE id=?",
                    (row["title"], json.dumps(meta), row["id"]),
                )
    return directory


def known_title(db, jid):
    with db.db() as conn:
        known = conn.execute(
            """SELECT title FROM records WHERE source='WhatsApp' AND kind='message'
            AND json_extract(meta,'$.chat')=? AND title<>? ORDER BY date DESC LIMIT 1""",
            (identifier("WhatsApp", jid), jid.partition("@")[0]),
        ).fetchone()
        return known[0] if known else None


def live_message(event, db=None):
    if event.IsViewOnce or event.IsViewOnceV2 or event.IsViewOnceV2Extension or event.IsEphemeral:
        return None
    info = event.Info
    source = info.MessageSource
    jid = source.Chat.User + "@" + source.Chat.Server
    title = known_title(db, jid) if db is not None else None
    if not title and not (source.IsGroup or source.IsFromMe or source.Chat.Server == "g.us"):
        title = info.Pushname
    row = wa_item(
        jid, info.ID, info.Timestamp, title, event.Message, source.IsFromMe, info.Pushname
    )
    if row and not source.IsFromMe and source.Sender.User:
        row["meta"]["participant"] = identifier(
            "WhatsApp", source.Sender.User + "@" + source.Sender.Server
        )
    return row


async def read_whatsapp(home, db, seconds):
    from neonize.aioze.client import NewAClient
    from neonize.aioze.events import (
        ConnectedEv,
        ConnectFailureEv,
        DisconnectedEv,
        HistorySyncEv,
        LoggedOutEv,
        MessageEv,
    )
    from neonize.exc import NeonizeError
    from neonize.proto.Neonize_pb2 import ConnectFailureReason

    from .whatsapp_history import WatchClient

    # A bounded sync collects deliveries only. The long-running watcher is the sole
    # owner of the linked session and the only process permitted to ask for history.
    watch = seconds is None
    client = WatchClient(home, db) if watch else NewAClient(str(home / "whatsapp.db"))
    register_qr = client.qr if watch else client.event.qr
    ready = asyncio.Event()
    lost = asyncio.Event()
    signed_out = False
    count = 0
    linked = linked_at(db, "whatsapp")
    directory = ({}, set())

    @register_qr
    async def needs_login(*_):
        nonlocal signed_out
        signed_out = True
        lost.set()
        ready.set()

    @client.event(LoggedOutEv)
    async def logout(*_):
        await needs_login()

    @client.event(DisconnectedEv)
    async def disconnected(*_):
        lost.set()
        ready.set()

    @client.event(ConnectFailureEv)
    async def failed(_, event):
        if event.Reason in (
            ConnectFailureReason.GENERIC,
            ConnectFailureReason.INTERNAL_SERVER_ERROR,
            ConnectFailureReason.SERVICE_UNAVAILABLE,
        ):
            await disconnected()
        else:
            await needs_login()

    @client.event(ConnectedEv)
    async def connected(*_):
        ready.set()

    @client.event(HistorySyncEv)
    async def history(_, event):
        nonlocal count, directory
        cutoff = history_cutoff(setup.load(home)["history"]).isoformat()
        entries = [(r, m) for r, m in history_entries(event) if r["date"] >= cutoff]
        if entries:
            titles = {
                identifier("WhatsApp", chat.ID): known_title(db, chat.ID)
                for chat in event.Data.conversations
                if chat.ID.endswith("@g.us") and not chat.name
            }
            directory = wa_directory(home)
            for row, _ in entries:
                if title := titles.get(row["meta"]["chat"]):
                    row["title"] = title
                identify_whatsapp(row, directory)
            db.put([r for r, _ in entries], insert_only=True)
            count += len(entries)
        if watch:
            client.history.received(event.Data)
            await client.history.restore_files(entries)

    @client.event(MessageEv)
    async def incoming(_, event):
        nonlocal count
        row = live_message(event, db)
        if row:
            identify_whatsapp(row, directory)
            if linked and row["date"] < linked.isoformat():
                if row["date"] >= history_cutoff(setup.load(home)["history"]).isoformat():
                    db.put([row], insert_only=True)
                return
            await download(home, row, lambda: client.download_any(wa_content(event.Message)))
            store_message(db, row)
            count += 1
            db.status("WhatsApp", count, "Receiving")

    def check_connection():
        if signed_out:
            raise PermissionError("Pair WhatsApp first.")
        if lost.is_set():
            raise ConnectionError("WhatsApp disconnected.")

    try:
        task = await client.connect()
    except NeonizeError as error:
        raise ConnectionError("WhatsApp connection failed.") from error
    try:
        await asyncio.wait_for(ready.wait(), timeout=45)
        check_connection()
        directory = await asyncio.to_thread(refresh_whatsapp, db)
        db.status("WhatsApp", count, "Receiving")
        monitor = asyncio.create_task(lost.wait())
        recovery = asyncio.create_task(client.history.run()) if watch else None
        try:
            await monitor_connection(
                db, "WhatsApp", [monitor, task], lambda: client.is_connected, seconds
            )
        finally:
            monitor.cancel()
            if recovery is not None:
                recovery.cancel()
                await asyncio.gather(recovery, return_exceptions=True)
            await asyncio.gather(monitor, return_exceptions=True)
        check_connection()
        if task.done():
            task.result()
            raise ConnectionError("Connection ended.")
        db.status("WhatsApp", count, "Delivery window closed")
    except NeonizeError as error:
        raise ConnectionError("WhatsApp connection ended.") from error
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


def transient(error):
    if isinstance(error, httpx.HTTPStatusError):
        return error.response.status_code in (408, 429) or error.response.status_code >= 500
    return isinstance(
        error, (ConnectionError, TimeoutError, socket.gaierror, httpx.TransportError)
    ) or (
        isinstance(error, OSError)
        and error.errno in (errno.ENETDOWN, errno.ENETUNREACH, errno.EHOSTUNREACH)
    )


def watch(home, source):
    """Retry transport interruptions. Invalid credentials and bad data need attention."""
    db = Store(home)
    logging.disable(logging.INFO)
    if source.removesuffix("-sent") in mailbox.HOSTS:
        try:
            return mailbox.watch_folder(
                home, db, source.removesuffix("-sent"), source.endswith("-sent")
            )
        except Exception as error:  # noqa: BLE001 - redact provider diagnostics
            raise SystemExit("Sync stopped · " + type(error).__name__) from None
    name = {"whatsapp": "WhatsApp", "telegram": "Telegram", "calendar": "Calendar"}.get(source)
    if not name:
        raise ValueError("Unknown source.")
    delay = 1
    while True:
        began = monotonic()
        try:
            if source == "whatsapp":
                asyncio.run(read_whatsapp(home, db, None))
            elif source == "telegram":
                asyncio.run(read_telegram(db, watch=True))
            else:
                refresh_calendar(home, db)
                delay = 1
                sleep(120)
                continue
            raise ConnectionError("Watcher disconnected.")
        except Exception as error:  # noqa: BLE001 - redact provider diagnostics
            reason = type(error).__name__
            if not transient(error):
                db.stopped(name, reason)
                raise SystemExit("Sync stopped · " + reason) from None
            if monotonic() - began >= 120:
                delay = 1
            db.stopped(name, f"{reason} · reconnecting in {delay}s")
            sleep(delay)
            delay = min(delay * 2, 60)
