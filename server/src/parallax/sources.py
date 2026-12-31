"""Explicit ingestion only. Only live changes enter the opt-in context worker."""

import asyncio
import errno
import hashlib
import io
import json
import logging
import re
import socket
import sqlite3
import sys
from contextlib import closing
from datetime import UTC, datetime, timedelta
from time import monotonic, sleep

import httpx

from . import archive, chat_images, chat_unread, mailbox, setup, tools_files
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
HISTORICAL_MEDIA = "Historical attachment, metadata only"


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
        "status": HISTORICAL_MEDIA,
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


async def download(home, row, fetch, *, propagate=False):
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

            def save():
                signature = image_signature(data) if item["mime"].startswith("image/") else None
                result = tools_files.export(home, data, item["name"], item["mime"])
                result["sha256"] = hashlib.sha256(data).hexdigest()
                if signature:
                    result["visual"] = signature
                return result

            # Cancellation cannot stop a file write already running on another thread.
            write = asyncio.create_task(asyncio.to_thread(save))
            try:
                row["meta"]["media"] = await asyncio.shield(write)
            except asyncio.CancelledError:
                tools_files.remove_export(home, (await write)["path"])
                raise
        if item["mime"].split(";")[0].lower() == "text/calendar" or item["name"].lower().endswith(
            ".ics"
        ):
            row["meta"]["invitation"] = True
            row["body"] += "\n" + data[:16000].decode("utf-8", errors="replace")
    except Exception as exc:  # retain the caption and report unavailable media
        if propagate:
            raise
        item["status"] = "Download failed · " + type(exc).__name__


def linked_at(db, provider):
    with db.db() as conn:
        entry = conn.execute(
            "SELECT linked_at FROM accounts WHERE provider=?", (provider,)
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
    from .database.settings import attention_enabled

    with db.db() as conn:
        account = conn.execute(
            "SELECT linked_at FROM accounts WHERE provider=?", (row["source"].lower(),)
        ).fetchone()
        starts = [attention_enabled(conn), account[0] if account else None]
    live = all(row["date"] >= when for when in starts if when and when != "now")
    db.put([row], live=live and (not previous or previous["body"] != row["body"]))
    if previous:
        path = previous["meta"].get("media", {}).get("path")
        if path and path != row["meta"].get("media", {}).get("path"):
            tools_files.remove_export(db.path.parent, path)


def expires(msg):
    return msg.ttl_period or getattr(msg.media, "ttl_seconds", None)


def international_phone(value):
    if value and re.fullmatch(r"\+?[1-9][0-9]{6,14}", value):
        return "+" + value.removeprefix("+")


def telegram_chat(entity):
    from telethon import types

    if isinstance(entity, types.User) and entity.is_self:
        return {"self_chat": True}
    routing = {}
    if username := getattr(entity, "username", None):
        routing["conversation_username"] = username
    if isinstance(entity, types.User) and (phone := international_phone(entity.phone)):
        routing["conversation_phone"] = phone
    return routing


def telegram_row(msg, channel, title, routing=None):
    from telethon import types, utils

    if expires(msg) or msg.date is None:
        return None
    attachment = None
    if isinstance(msg.media, (types.MessageMediaPhoto, types.MessageMediaDocument)) and msg.file:
        mime = msg.file.mime_type or "application/octet-stream"
        if not msg.sticker:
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
    meta.update(routing or {})
    meta["group"] = channel < 0
    if not msg.out and not meta.get("self_chat"):
        if meta["group"] and (sender := getattr(msg, "sender_id", None)) is not None:
            meta["participant"] = identifier("Telegram", sender)
        phone = international_phone(getattr(msg.sender, "phone", None))
        if phone or meta.get("conversation_phone"):
            meta["sender_phone"] = phone or meta["conversation_phone"]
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


async def import_dialog(db, client, dialog, cutoff, choice, linked, deletions=None):
    # After a complete scan, read only newer history on reconnect. Live updates win races.
    key = identifier(dialog.id)
    routing = telegram_chat(dialog.entity)
    with db.db() as conn:
        saved = conn.execute(
            "SELECT scope,last_id FROM telegram_history WHERE chat_id=?", (key,)
        ).fetchone()
        # Align previously imported direct chats and public links without replaying messages.
        patch = {
            "conversation_username": None,
            "conversation_phone": None,
            "group": not dialog.is_user,
            "self_chat": None,
            **routing,
        }
        conn.execute(
            """UPDATE messages SET meta=json_patch(meta, CASE
                WHEN ? AND NOT json_extract(meta,'$.outgoing') THEN ? ELSE ? END)
               WHERE kind='message' AND source='Telegram' AND chat_id=?
               AND (json_extract(meta,'$.group') IS NOT ?
                    OR json_extract(meta,'$.self_chat') IS NOT ?
                    OR json_extract(meta,'$.conversation_username') IS NOT ?
                    OR json_extract(meta,'$.conversation_phone') IS NOT ?)""",
            (
                dialog.is_user,
                json.dumps({**patch, "sender_phone": patch["conversation_phone"]}),
                json.dumps(patch),
                identifier("Telegram", dialog.id),
                patch["group"],
                patch["self_chat"],
                patch["conversation_username"],
                patch["conversation_phone"],
            ),
        )
    last = 0
    if saved:
        previous, watermark = saved
        if previous == choice:
            last = watermark
    rows = []
    count = 0
    newest = last

    def flush():
        # A deletion can arrive between pages of an in-progress history scan.
        kept = [row for mid, row in rows if not deletions or not deletions.deleted(dialog.id, mid)]
        if kept:
            db.put(kept, insert_only=True)
        rows.clear()

    async for msg in client.iter_messages(dialog.entity, limit=None, min_id=last):
        if msg.date and msg.date < cutoff:
            break
        newest = max(newest, msg.id)
        row = telegram_row(msg, dialog.id, dialog.name, routing)
        if row:
            if dialog.is_user and dialog.name:
                row["meta"].setdefault("speaker", dialog.name)
            count += 1
            if linked and msg.date >= linked:
                # Replayed history must not replace a newer edit or enqueue a
                # second job when the title or attachment preview has changed.
                if not db.get(row["id"]):
                    await telegram_live(
                        db, msg, row, catchup=True, deletions=deletions, peer=dialog.id
                    )
                continue
            rows.append((msg.id, row))
            if len(rows) >= 200:
                flush()
    flush()
    with db.db() as conn:
        conn.execute(
            "INSERT OR REPLACE INTO telegram_history(chat_id,scope,last_id) VALUES(?,?,?)",
            (key, choice, newest),
        )
    return count


def pending_telegram_images(db, cutoff):
    # Stored ids are opaque. Search only chats with eligible, never-attempted images.
    pending = {}
    with db.db() as conn:
        for key, chat, when in conn.execute(
            """SELECT id,chat_id,date FROM messages
               WHERE source='Telegram' AND kind='message' AND date>=?
               AND json_extract(meta,'$.media.status')=?
               AND json_extract(meta,'$.media.mime') LIKE 'image/%'
               AND json_extract(meta,'$.media.bytes') BETWEEN 1 AND ?
               AND json_extract(meta,'$.media.path') IS NULL ORDER BY date DESC""",
            (cutoff.isoformat(), HISTORICAL_MEDIA, MEDIA_LIMIT),
        ):
            pending.setdefault(chat, {})[key] = datetime.fromisoformat(when)
    return pending


async def recover_telegram_image(db, msg, peer, key, linked, allowed):
    if expires(msg) or not allowed() or getattr(msg, "chat_id", None) != peer:
        return
    fresh = telegram_row(msg, peer, "Telegram")
    original = db.get(key)
    if not original or not fresh or fresh["id"] != key:
        return
    prior = original["meta"].get("media", {})
    media = fresh["meta"].get("media")
    if (
        not media
        or prior != media
        or not media["mime"].startswith("image/")
        or not 0 < (media["bytes"] or 0) <= MEDIA_LIMIT
        or fresh["date"] != original["date"]
        or fresh["body"] != original["body"]
        or fresh["meta"]["outgoing"] != original["meta"]["outgoing"]
        or fresh["meta"]["chat"] != original["meta"]["chat"]
    ):
        return

    def check_size(received, _total):
        if received > MEDIA_LIMIT:
            raise ValueError("Image too large.")

    await download(
        db.path.parent,
        fresh,
        lambda: msg.download_media(file=bytes, progress_callback=check_size),
        propagate=True,
    )
    saved = fresh["meta"]["media"]
    changed = 0
    try:
        if not allowed():
            return
        # Never recreate a deletion or undo a live edit. Patching only the file also
        # bypasses store_message and therefore never queues assistant work.
        with db.db() as conn:
            changed = conn.execute(
                """UPDATE messages SET meta=json_set(meta,'$.media',json(?))
                   WHERE id=? AND kind='message' AND source='Telegram' AND date=? AND body=?
                   AND json_extract(meta,'$.media')=json(?)
                   AND EXISTS (SELECT 1 FROM accounts WHERE provider='telegram'
                               AND linked_at=?)""",
                (
                    json.dumps(saved),
                    key,
                    original["date"],
                    original["body"],
                    json.dumps(prior),
                    linked.isoformat(),
                ),
            ).rowcount
    finally:
        if not changed and saved.get("path"):
            tools_files.remove_export(db.path.parent, saved["path"])
    return bool(changed)


async def telegram_images(db, client, dialogs, linked, choice):
    """One pass on the authenticated watcher, independent of the import cursor."""
    from telethon import errors, types

    log = logging.getLogger(__name__)

    def allowed():
        state = setup.load(db.path.parent)
        return (
            state["complete"] and state["history"] == choice and linked_at(db, "telegram") == linked
        )

    if not linked or choice == "none" or not allowed():
        return
    pending = pending_telegram_images(db, history_cutoff(choice))
    jobs = list(pending.items())
    delayed = False
    for chat, missing in jobs:
        if (peer := dialogs.get(chat)) is None:
            continue
        try:
            for category in (types.InputMessagesFilterPhotos, types.InputMessagesFilterDocument):
                if not missing:
                    break
                await asyncio.sleep(1)
                if not allowed():
                    return
                earliest = min(missing.values())
                async for msg in client.iter_messages(
                    peer,
                    filter=category(),
                    offset_date=max(missing.values()) + timedelta(seconds=1),
                    wait_time=1,
                ):
                    if msg.date and msg.date < earliest:
                        break
                    key = identifier("Telegram", peer, msg.id)
                    if key not in missing:
                        continue
                    await asyncio.sleep(0.3)
                    if not allowed():
                        return
                    if await recover_telegram_image(db, msg, peer, key, linked, allowed):
                        del missing[key]
                        if not missing:
                            break
            # A completed filtered pass did not return a matching accessible image.
            # Do not repeat those searches on every reconnect.
            if missing and allowed():
                with db.db() as conn:
                    conn.executemany(
                        """UPDATE messages SET meta=json_set(meta,'$.media.status','Photo unavailable')
                           WHERE source='Telegram' AND kind='message' AND id=?
                           AND json_extract(meta,'$.media.path') IS NULL
                           AND json_extract(meta,'$.media.status')=?""",
                        [(key, HISTORICAL_MEDIA) for key in missing],
                    )
        except errors.FloodWaitError as error:
            log.info("Telegram paused image retrieval for %d seconds", error.seconds)
            await asyncio.sleep(error.seconds + 1)
            if delayed:
                return
            delayed = True
            jobs.append((chat, missing))
        except (errors.RPCError, OSError, ValueError) as error:
            log.info("Telegram image retrieval incomplete (%s)", type(error).__name__)


async def telegram_live(db, msg, row, *, catchup=False, deletions=None, peer=None):
    from telethon import errors, utils

    meta = row["meta"]
    if not meta.get("speaker") and msg.sender_id is not None:
        try:
            async with asyncio.timeout(12):
                sender = await msg.get_sender()
                name = utils.get_display_name(sender)
            phone = international_phone(getattr(sender, "phone", None))
            if phone and not meta["outgoing"] and not meta.get("self_chat"):
                meta["sender_phone"] = phone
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
    # Audio and video are archive-only. Keep the established image/document cache.
    if not archive.recording(row) or archive.requested(db, row):
        await download(db.path.parent, row, lambda: msg.download_media(file=bytes))
    if deletions and deletions.deleted(peer, msg.id):
        if path := meta.get("media", {}).get("path"):
            tools_files.remove_export(db.path.parent, path)
        return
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
    from telethon import errors, events, types, utils

    from .pair import telegram
    from .telegram_deletions import TelegramDeletions

    home = db.path.parent
    client = telegram()
    ready = False
    count = 0
    linked = linked_at(db, "telegram")
    choice = setup.load(home)["history"]
    dialogs = {}
    unread = chat_unread.TelegramUnread(db)
    deletions = TelegramDeletions(db, dialogs, unread)

    async def peers():
        return dialogs

    async def picture(peer):
        return await client.download_profile_photo(peer, file=bytes, download_big=False)

    async def receive(event):
        nonlocal count
        unread.changed(event.chat_id)
        msg = event.message
        if expires(msg) or event.chat_id is None:
            return
        peer = event.chat_id
        dialogs[identifier("Telegram", peer)] = peer
        with deletions.delivery(peer, msg.id):
            chat = await event.get_chat()
            if deletions.deleted(peer, msg.id):
                return
            row = telegram_row(msg, peer, utils.get_display_name(chat), telegram_chat(chat))
            if not row:
                return
            if linked and msg.date < linked:
                if msg.date >= history_cutoff(choice):
                    db.put([row], insert_only=True)
                return
            await telegram_live(db, msg, row, deletions=deletions, peer=peer)
            count += 1
            if ready:
                db.status("Telegram", count, "Receiving")

    async def deleted(event):
        deletions.remove(event.chat_id, event.deleted_ids)

    async def read(event):
        if not event.contents:
            unread.changed(event.chat_id)

    async def dialog_changed(update):
        if isinstance(update, types.UpdateFolderPeers):
            for folder in update.folder_peers:
                unread.changed(utils.get_peer_id(folder.peer))
        elif identifier("Telegram", update.user_id) in dialogs:
            unread.changed(update.user_id)

    if watch:
        chat_unread.reset(db, "Telegram")
        client.add_event_handler(read, events.MessageRead(inbox=True))
        client.add_event_handler(receive, events.NewMessage())
        client.add_event_handler(receive, events.MessageEdited())
        client.add_event_handler(deleted, events.MessageDeleted())
        client.add_event_handler(
            dialog_changed, events.Raw((types.UpdateFolderPeers, types.UpdateUser))
        )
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
                if watch:
                    dialogs[identifier("Telegram", dialog.id)] = dialog.id
                unread.snapshot(
                    dialog.id, getattr(dialog, "dialog", dialog), dialog.entity, watch=watch
                )
                loaded = await import_dialog(db, client, dialog, cutoff, choice, linked, deletions)
                count += loaded
                db.status("Telegram", count, "Loading history")
        deletions.loaded()
        ready = True
        db.status("Telegram", count, "Receiving" if watch else "History imported")
        if watch:
            listener = asyncio.ensure_future(client.run_until_disconnected())
            photos = asyncio.create_task(chat_images.refresh(db, "Telegram", peers, picture))
            images = asyncio.create_task(telegram_images(db, client, dialogs, linked, choice))
            attachments = asyncio.create_task(archive.telegram_worker(db, client, dialogs))
            counts = asyncio.create_task(unread.refresh(client))
            try:
                await monitor_connection(db, "Telegram", [listener], lambda: client.is_connected())
                await listener
            finally:
                listener.cancel()
                photos.cancel()
                images.cancel()
                attachments.cancel()
                counts.cancel()
                await asyncio.gather(
                    listener, photos, images, attachments, counts, return_exceptions=True
                )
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
    for field in ("imageMessage", "documentMessage", "audioMessage", "videoMessage"):
        if content.HasField(field):
            item = getattr(content, field)
            if getattr(item, "viewOnce", False):
                return None
            name = (
                getattr(item, "fileName", "")
                or getattr(item, "title", "")
                or field.removesuffix("Message")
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
            text = (getattr(item, "caption", "") + "\n[" + name + "]").strip()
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


def wa_phone(jid):
    user, _, server = jid.partition("@")
    if server == "s.whatsapp.net":
        return international_phone(user.partition(":")[0])


def wa_item(channel, mid, ts, name, message, mine, speaker=None):
    details = wa_details(message)
    if not (mid and channel and details and ts):
        return None
    text, meta, context = details
    phone = wa_phone(channel)
    group = channel.endswith("@g.us")
    title = name or phone or ("WhatsApp group" if group else "WhatsApp chat")
    row = record("WhatsApp", channel, mid, instant(ts), title, text, mine)
    row["meta"].update(meta)
    row["meta"]["group"] = group
    if phone:
        row["meta"]["conversation_phone"] = phone
        if not mine:
            row["meta"]["sender_phone"] = phone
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
                    if phone := wa_phone(participant):
                        row["meta"]["sender_phone"] = phone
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
                names[identifier("WhatsApp", jid)] = (saved, profile or business, wa_phone(jid))
            for lid, phone in conn.execute("SELECT lid,pn FROM whatsmeow_lid_map"):
                key = identifier("WhatsApp", lid + "@lid")
                number = identifier("WhatsApp", phone + "@s.whatsapp.net")
                saved, profile, _ = names.get(number, (None, None, None))
                alias, display, _ = names.get(key, (None, None, None))
                phone = international_phone(phone)
                names[key] = (saved or alias, display or profile, phone)
                names[number] = (saved or alias, profile or display, phone)
                if number in own or key in own:
                    own.update((number, key))
    return names, own


def missing_sender(meta, directory):
    # An older page can introduce a participant whose phone mapping arrived
    # after the linked device first connected.
    participant = meta.get("participant")
    if not participant or meta.get("outgoing") or meta.get("sender_phone"):
        return False
    contact = directory[0].get(participant)
    return not contact or not contact[2]


def identify_whatsapp(row, directory):
    names, own = directory
    meta = row["meta"]
    chat = meta["chat"]
    saved, display, phone = names.get(chat, (None, None, None))
    # Earlier imports used a bare routing ID as a title. Only restore a phone if
    # the stored chat hash proves this was a phone JID.
    title = row["title"]
    if title.isascii() and title.isdigit():
        if chat == identifier("WhatsApp", title + "@s.whatsapp.net"):
            phone = international_phone(title)
        elif chat == identifier("WhatsApp", title + "@lid"):
            row["title"] = "WhatsApp chat"
        elif chat == identifier("WhatsApp", title + "@g.us"):
            meta["group"] = True
            row["title"] = "WhatsApp group"
    if chat in own:
        meta["self_chat"] = True
        row["title"] = "Message yourself"
    elif (chat in names or phone) and not meta.get("group"):
        row["title"] = saved or display or phone or row["title"]
        meta["group"] = False
        if phone:
            meta["conversation_phone"] = phone
    if meta["outgoing"] or meta.get("self_chat"):
        meta["speaker"] = "me"
        meta.pop("sender_phone", None)
        if meta.get("self_chat"):
            meta.pop("conversation_phone", None)
        return
    sender = meta.get("participant") or (chat if chat in names and not meta.get("group") else None)
    saved, display, phone = names.get(sender, (None, None, None))
    if phone or meta.get("conversation_phone"):
        meta.setdefault("sender_phone", phone or meta["conversation_phone"])
    if meta.get("group") is False and meta.get("sender_phone"):
        meta.setdefault("conversation_phone", meta["sender_phone"])
    name = meta.get("speaker") or display or saved
    if name:
        meta["speaker"] = name
    if saved and name != saved:
        meta["contact_name"] = saved
    else:
        meta.pop("contact_name", None)


def fingerprint_downloads(db):
    # Files received before cross-chat matching shipped have no hashes yet.
    with db.db() as conn:
        files = conn.execute("""SELECT id,json_extract(meta,'$.media.path'),json_extract(meta,'$.media.mime')
            FROM messages WHERE kind='message' AND json_extract(meta,'$.media.path') IS NOT NULL
            AND json_extract(meta,'$.media.sha256') IS NULL""").fetchall()
    for mid, path, mime in files:
        try:
            data = tools_files.load(db.path.parent, path, MEDIA_LIMIT)
        except tools_files.MailError:
            continue
        patch = {"sha256": hashlib.sha256(data).hexdigest()}
        if (mime or "").startswith("image/") and (signature := image_signature(data)):
            patch["visual"] = signature
        with db.db() as conn:
            conn.execute(
                """UPDATE messages SET meta=json_patch(meta,?) WHERE id=?
                AND json_extract(meta,'$.media.path')=? AND json_extract(meta,'$.media.sha256') IS NULL""",
                (json.dumps({"media": patch}), mid, path),
            )


def refresh_whatsapp(db):
    """Repair names on older imports without replaying history or replacing a newer message."""
    home = db.path.parent
    directory = wa_directory(home)
    fingerprint_downloads(db)
    if not (home / "whatsapp.db").is_file():
        return directory
    # Older imports lost the sender. Match the exact chat and message ID on the paired
    # device. Only the routing columns are needed, no message content or key material.
    with closing(
        sqlite3.connect((home / "whatsapp.db").resolve().as_uri() + "?mode=ro", uri=True)
    ) as device:
        senders = {
            identifier("WhatsApp", chat, mid): (identifier("WhatsApp", sender), wa_phone(sender))
            for chat, mid, sender in device.execute(
                "SELECT chat_jid,message_id,sender_jid FROM whatsmeow_message_secrets WHERE chat_jid LIKE '%@g.us'"
            )
        }
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        rows = conn.execute("""SELECT * FROM messages WHERE source='WhatsApp' AND kind='message'
            AND id NOT IN (SELECT record FROM attention WHERE status IN ('pending','working'))""")
        for current in rows:
            row = db.unpack(current)
            meta = row["meta"]
            if sender := senders.get(row["id"]):
                meta["group"] = True
                if not meta["outgoing"]:
                    meta["participant"], phone = sender
                    if phone:
                        meta["sender_phone"] = phone
            identify_whatsapp(row, directory)
            if row["title"] != current["title"] or meta != json.loads(current["meta"]):
                conn.execute(
                    "UPDATE messages SET title=?,meta=? WHERE id=?",
                    (row["title"], json.dumps(meta), row["id"]),
                )
    return directory


def known_title(db, jid):
    with db.db() as conn:
        known = conn.execute(
            """SELECT title FROM messages WHERE source='WhatsApp' AND kind='message'
            AND chat_id=? AND title NOT IN (?, 'WhatsApp chat', 'WhatsApp group')
            ORDER BY date DESC LIMIT 1""",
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
        for sender in (source.Sender, source.SenderAlt):
            if phone := wa_phone(sender.User + "@" + sender.Server):
                row["meta"]["sender_phone"] = phone
                break
    return row


async def read_whatsapp(home, db, seconds):
    from neonize.aioze.client import NewAClient
    from neonize.aioze.events import (
        ChatMarkAsReadEv,
        ConnectedEv,
        ConnectFailureEv,
        DisconnectedEv,
        HistorySyncEv,
        LoggedOutEv,
        MessageEv,
    )
    from neonize.exc import NeonizeError
    from neonize.proto.Neonize_pb2 import ConnectFailureReason

    from .whatsapp_history import Anchor, WatchClient, imported, remember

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
    if watch:
        chat_unread.reset(db, "WhatsApp")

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
        if watch:
            chat_unread.whatsapp_snapshot(db, event.Data)
        cutoff = history_cutoff(setup.load(home)["history"]).isoformat()
        entries = [(r, m) for r, m in history_entries(event) if r["date"] >= cutoff]
        if entries:
            titles = {
                identifier("WhatsApp", chat.ID): known_title(db, chat.ID)
                for chat in event.Data.conversations
                if chat.ID.endswith("@g.us") and not chat.name
            }
            if (
                event.Data.syncType != event.Data.ON_DEMAND
                or not directory[0]
                or any(missing_sender(row["meta"], directory) for row, _ in entries)
            ):
                directory = await asyncio.to_thread(wa_directory, home)
            for row, _ in entries:
                if title := titles.get(row["meta"]["chat"]):
                    row["title"] = title
                identify_whatsapp(row, directory)
            db.put([r for r, _ in entries], insert_only=True)
            imported(db, event.Data, entries)
            count += len(entries)
        if watch:
            client.history.received(event.Data)
            await client.history.restore_files(entries)

    @client.event(ChatMarkAsReadEv)
    async def marked(_, event):
        if watch and not event.FromFullSync and event.Action.HasField("read"):
            jid = event.JID.User + "@" + event.JID.Server
            chat_unread.store(db, "WhatsApp", [(jid, None, not event.Action.read)])

    @client.event(MessageEv)
    async def incoming(_, event):
        nonlocal count, directory
        if watch:
            peer = event.Info.MessageSource.Chat
            # A newly delivered message doesn't establish the current unread total.
            chat_unread.store(db, "WhatsApp", [(peer.User + "@" + peer.Server, None, False)])
        row = live_message(event, db)
        if row:
            if missing_sender(row["meta"], directory):
                directory = await asyncio.to_thread(wa_directory, home)
            identify_whatsapp(row, directory)
            chat = event.Info.MessageSource.Chat
            remember(
                db,
                [
                    Anchor(
                        chat.User + "@" + chat.Server,
                        event.Info.ID,
                        row["meta"]["outgoing"],
                        int(instant(event.Info.Timestamp).timestamp()),
                    )
                ],
            )
            if linked and row["date"] < linked.isoformat():
                if row["date"] >= history_cutoff(setup.load(home)["history"]).isoformat():
                    db.put([row], insert_only=True)
                return
            if not archive.recording(row) or archive.requested(db, row):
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
        background = []
        if watch:
            background = [
                asyncio.create_task(client.history.run()),
                asyncio.create_task(client.photos()),
            ]
        try:
            await monitor_connection(
                db, "WhatsApp", [monitor, task], lambda: client.is_connected, seconds
            )
        finally:
            monitor.cancel()
            for job in background:
                job.cancel()
            await asyncio.gather(monitor, *background, return_exceptions=True)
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


def stop_watcher(error, reason):
    # A broken login, rejected request or inconsistent folder needs operator attention.
    # Let systemd retry process failures, including unexpected runtime exceptions.
    message = "Sync stopped · " + reason
    if isinstance(error, (RuntimeError, sqlite3.OperationalError, MemoryError)):
        raise SystemExit(message) from None
    print(message, file=sys.stderr, flush=True)
    raise SystemExit(78) from None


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
            stop_watcher(error, type(error).__name__)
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
            if isinstance(error, httpx.HTTPStatusError):
                reason = f"HTTP {error.response.status_code}"
            if not transient(error):
                db.stopped(name, reason)
                stop_watcher(error, reason)
            if monotonic() - began >= 120:
                delay = 1
            db.stopped(name, f"{reason} · reconnecting in {delay}s")
            sleep(delay)
            delay = min(delay * 2, 60)
