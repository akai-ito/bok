"""Small, private previews. Message lookups never fetch from a remote service."""

import asyncio
import base64
import hashlib
import io
import json
import logging
import time

from PIL import Image, ImageOps

from . import tools_files
from .mailbox import MailError

log = logging.getLogger(__name__)

DAY = 24 * 60 * 60
MAX_CHATS = 128
MAX_PICTURE = 2 * 1024**2


def preview(data, size):
    try:
        with Image.open(io.BytesIO(data)) as image:
            if image.width * image.height > 32_000_000:
                return None
            image.thumbnail((size, size))
            frame = ImageOps.exif_transpose(image).convert("RGB")
            buffer = io.BytesIO()
            frame.save(buffer, format="JPEG", quality=85)
            return buffer.getvalue()
    except (ValueError, SyntaxError, OSError, Image.DecompressionBombError):
        return None


def message_image(db, key):
    from .sources import MEDIA_LIMIT

    row = db.get(key)
    if not row or row["kind"] != "message" or row["source"] not in ("WhatsApp", "Telegram"):
        return None
    media = row["meta"].get("media") or {}
    if not media.get("path") or not media.get("mime", "").startswith("image/"):
        return None
    try:
        data = tools_files.load(db.path.parent, media["path"], MEDIA_LIMIT)
    except MailError:
        return None
    if hashlib.sha256(data).hexdigest() != media.get("sha256"):
        return None
    return preview(data, 1200)


def picture_key(source, chat):
    return "profile." + source.lower() + "." + chat


def picture(db, chat):
    with db.db() as conn:
        row = conn.execute(
            """SELECT value FROM preferences WHERE key IN (?,?)
               AND json_extract(value,'$.until') > ?""",
            (picture_key("WhatsApp", chat), picture_key("Telegram", chat), time.time()),
        ).fetchone()
    if row and (content := json.loads(row[0])["jpeg"]):
        return base64.b64decode(content)


async def collect(db, source, peers, fetch):
    """One bounded pass on the owning watcher. Never create another session."""
    prefix = picture_key(source, "")
    with db.db() as conn:
        conn.execute(
            "DELETE FROM preferences WHERE key GLOB ? AND json_extract(value,'$.until')<=?",
            (prefix + "*", time.time()),
        )
        known = {
            row[0][len(prefix) :]
            for row in conn.execute("SELECT key FROM preferences WHERE key GLOB ?", (prefix + "*",))
        }
        recent = conn.execute(
            """SELECT json_extract(meta,'$.chat') AS chat FROM records
               WHERE source=? AND kind='message' AND NOT coalesce(json_extract(meta,'$.self_chat'),0)
               GROUP BY chat ORDER BY max(date) DESC LIMIT ?""",
            (source, MAX_CHATS),
        ).fetchall()
    for (chat,) in recent:
        if chat not in peers or chat in known:
            continue
        await asyncio.sleep(1)
        try:
            async with asyncio.timeout(12):
                data = await fetch(peers[chat])
            image = None
            if data and len(data) <= MAX_PICTURE:
                image = await asyncio.to_thread(preview, data, 144)
            entry = {
                "until": time.time() + DAY,
                "jpeg": base64.b64encode(image).decode() if image else None,
            }
            with db.db() as conn:
                conn.execute(
                    """INSERT OR REPLACE INTO preferences(key,value)
                       SELECT ?,? WHERE EXISTS (SELECT 1 FROM records
                       WHERE source=? AND kind='message' AND json_extract(meta,'$.chat')=?)""",
                    (picture_key(source, chat), json.dumps(entry), source, chat),
                )
        except Exception as exc:  # noqa: BLE001 - different provider errors cannot interrupt delivery
            log.info("Profile picture unavailable on %s (%s)", source, type(exc).__name__)
            if type(exc).__name__ in {"FloodWaitError", "TimeoutError"}:
                break


async def refresh(db, source, peers, fetch):
    # Keep picture work outside ingestion. Never wait on a photo to deliver a message.
    await asyncio.sleep(10)
    while True:
        try:
            await collect(db, source, await peers(), fetch)
        except Exception as exc:  # noqa: BLE001 - optional work on the live watcher
            log.warning("Could not refresh pictures on %s (%s)", source, type(exc).__name__)
        await asyncio.sleep(DAY)
