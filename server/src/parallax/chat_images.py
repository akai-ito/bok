"""Small, private previews. Message lookups never fetch from a remote service."""

import asyncio
import hashlib
import io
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


def picture(db, chat):
    with db.db() as conn:
        row = conn.execute(
            "SELECT jpeg FROM profile_photos WHERE chat_id=? AND expires>?", (chat, time.time())
        ).fetchone()
        return row[0] if row else None


async def collect(db, source, peers, fetch):
    """One bounded pass on the owning watcher. Never create another session."""
    with db.db() as conn:
        conn.execute(
            "DELETE FROM profile_photos WHERE source=? AND expires<=?", (source, time.time())
        )
        known = {
            row[0]
            for row in conn.execute("SELECT chat_id FROM profile_photos WHERE source=?", (source,))
        }
        recent = conn.execute(
            """SELECT chat_id AS chat FROM messages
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
            with db.db() as conn:
                conn.execute(
                    """INSERT OR REPLACE INTO profile_photos(source,chat_id,expires,jpeg)
                       SELECT ?,?,?,? WHERE EXISTS (SELECT 1 FROM messages WHERE source=? AND chat_id=?)""",
                    (source, chat, time.time() + DAY, image, source, chat),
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
