"""Archive eligible attachments separately from each connector's working cache."""

import asyncio
import hashlib
import io
import logging
import shutil
from contextlib import asynccontextmanager
from email.message import EmailMessage
from http import HTTPStatus
from pathlib import Path
from typing import Literal

from fastapi import HTTPException
from PIL import Image
from pydantic import BaseModel, ConfigDict

from parallax import mail_drafts, mailbox, setup, tools_files
from parallax.database import attachments, files

log = logging.getLogger(__name__)
# Leave room for SQLite, the journal and a bounded connector download in flight.
RESERVE = 1024**3
MAX_MEDIA = 50 * 1024**2


class Policy(BaseModel):
    model_config = ConfigDict(extra="forbid")
    mode: Literal["on_demand", "new", "all"]


def low_space(home: Path) -> bool:
    return shutil.disk_usage(home).free < RESERVE + MAX_MEDIA


def install(app, home, db):
    def report(conn, provider, total_bytes):
        result = files.report(conn, provider)
        result["total_bytes"] = total_bytes
        result["paused"] = result["mode"] != "on_demand" and low_space(home)
        result["scanning"] = False
        if provider in mailbox.HOSTS and result["mode"] == "all":
            cfg = setup.config(home, provider)
            if setup.available(cfg):
                scan, gaps = attachments.coverage(conn, provider, folders(cfg))
                result["scanning"] = bool(scan)
                result["gaps"] += gaps
            else:
                result["gaps"] += 1
        return result

    @app.get("/v1/files/archive")
    def accounts():
        with db.db() as conn:
            total_bytes = attachments.total_bytes(conn)
            return [
                report(conn, provider, total_bytes)
                for provider in setup.PROVIDERS
                if setup.config(home, provider) is not None
            ]

    @app.put("/v1/files/archive/{provider}")
    def configure(provider: str, policy: Policy):
        with db.db() as conn:
            conn.execute("BEGIN IMMEDIATE")
            if provider not in setup.PROVIDERS or setup.config(home, provider) is None:
                raise HTTPException(HTTPStatus.NOT_FOUND, "Connect the account first.")
            files.configure(conn, provider, policy.mode)
            return report(conn, provider, attachments.total_bytes(conn))

    @app.get("/v1/files/attachments/{key}")
    def linked_files(key: str):
        with db.db() as conn:
            return files.linked(conn, key)


def requested(db, row) -> bool:
    if low_space(db.path.parent):
        return False
    with db.db() as conn:
        return files.enabled(conn, row["source"].lower(), row["date"])


def eligible(part, data: bytes) -> bool:
    # Never follow remote URLs. Inline signatures, tracking pixels and
    # the HTML body are not attachments, even if a mailer supplied a name.
    if not data or part.get_content_disposition() == "inline":
        return False
    if part.get_content_maintype() == "image":
        if part.get_content_disposition() != "attachment":
            return False
        try:
            with Image.open(io.BytesIO(data)) as image:
                return min(image.size) > 2
        except (OSError, Image.DecompressionBombError):
            # An unrecognised format may still be a legitimate, explicitly attached file.
            return len(data) > 2048
    return bool(
        part.get_filename()
        or part.get_content_disposition() == "attachment"
        or part.get_content_type() == "text/calendar"
    )


def stored_mail_part(db, row: dict, number: int) -> EmailMessage | None:
    """Use an archived attachment without reopening or marking its original message."""
    with db.db() as conn:
        item = attachments.mail_part(conn, row["id"], number)
    if not item:
        return None
    cfg = mailbox.account(db.path.parent, row["meta"]["provider"])
    if cfg["key"] != row["meta"].get("account"):
        raise mailbox.MailError("The original mail account is no longer connected.")
    path = tools_files.object_path(db.path.parent, item["sha256"])
    if path.is_symlink() or not path.is_file() or path.stat().st_size != item["bytes"]:
        raise mailbox.MailError("The archived file is unavailable.")
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != item["sha256"]:
        raise mailbox.MailError("The archived file changed.")
    major, minor = item["mime"].split("/", 1)
    part = EmailMessage()
    part.set_content(data, maintype=major, subtype=minor, filename=item["name"])
    if major == "text":
        part.set_param("charset", "utf-8")
    return part


def mail_parts(client, cfg, row):
    message = mail_drafts.original(client, cfg, row)
    result = []
    for number, part in mail_drafts.parts(message).items():
        data = part.get_payload(decode=True)
        if eligible(part, data):
            result.append(
                (number, part.get_filename() or "attachment", part.get_content_type(), data)
            )
    return result


def cached(home: Path, media: dict) -> bytes:
    data = tools_files.load(home, media["path"], MAX_MEDIA)
    if not data or hashlib.sha256(data).hexdigest() != media.get("sha256"):
        raise mailbox.MailError("The cached attachment changed.")
    return data


def archive_row(db, provider: str, key: str, *, client=None, cfg=None) -> None:
    """Recheck consent and source identity after I/O. Never write provider bodies to logs."""
    home = db.path.parent
    row = db.get(key)
    if not row:
        with db.db() as conn:
            files.finish(conn, key, gap=True)
        return
    if low_space(home):
        return
    meta = row["meta"]
    received = meta.get("received") or row["date"]
    with db.db() as conn:
        if not files.enabled(conn, provider, received):
            return
    try:
        if meta.get("ephemeral") or meta.get("viewOnce") or meta.get("blocked"):
            parts = []
        elif row["kind"] == "mail":
            parts = mail_parts(client, cfg, row)
        else:
            media = meta["media"]
            parts = [(0, media["name"], media["mime"], cached(home, media))]
        with db.db() as conn:
            conn.execute("BEGIN IMMEDIATE")
            if not files.enabled(conn, provider, received) or low_space(home):
                return
            if not files.current(conn, provider, row):
                return
            for number, name, mime, data in parts:
                files.attach(conn, home, key, number, data=data, name=name, mime=mime)
            files.finish(conn, key)
    except Exception as exc:  # noqa: BLE001 - one denied or malformed item must not block the queue
        if not low_space(home):
            with db.db() as conn:
                if files.enabled(conn, provider, received) and files.current(conn, provider, row):
                    files.finish(conn, key, gap=True)
            log.info("Attachment unavailable (%s)", type(exc).__name__)


def folders(cfg):
    return ["INBOX", cfg["folders"]["sent"]]


def older_mail(db, client, cfg, folder: str) -> None:
    """Scan older mail backwards in bounded pages, including before the ordinary 60-message sync."""
    if low_space(db.path.parent):
        return
    provider = cfg["provider"]
    with db.db() as conn:
        if files.mode(conn, provider) != "all":
            return
        cursor = attachments.cursor(conn, provider, folder)
    selected = client.select_folder(folder, readonly=True)
    validity = selected[b"UIDVALIDITY"]
    if cursor and cursor["next_uid"] <= 0:
        return
    if cursor and (cursor["account"] != cfg["key"] or cursor["uid_validity"] != validity):
        # Never apply an old UID to a new mailbox or a recreated folder.
        with db.db() as conn:
            attachments.checkpoint(conn, cfg, folder, validity, -1, [])
        return
    upper = cursor["next_uid"] if cursor else selected.get(b"UIDNEXT", 0) - 1
    if upper < 0:
        upper = max(client.search(["ALL"]), default=0)
    lower = max(1, upper - 499)
    ids = client.search(["UID", f"{lower}:{upper}"]) if upper else []
    page = sorted((i for i in ids if lower <= i <= upper), reverse=True)[:20]
    next_uid = page[-1] - 1 if len(page) == 20 else lower - 1
    rows = mailbox.fetch_rows(client, cfg, folder, validity, page, sent=folder != "INBOX")
    if mailbox.account(db.path.parent, provider)["key"] != cfg["key"]:
        return
    with db.db() as conn:
        attachments.checkpoint(conn, cfg, folder, validity, next_uid, rows)


def process(db) -> None:
    """One small batch per account. Disconnected accounts never start a session."""
    home = db.path.parent
    tools_files.collect(db)
    if not setup.load(home)["complete"] or low_space(home):
        return
    for provider in setup.ready(home):
        with db.db() as conn:
            keys = files.pending(conn, provider)
            mode = files.mode(conn, provider)
        if provider in mailbox.HOSTS:
            if not keys and mode != "all":
                continue
            try:
                cfg = mailbox.account(home, provider)
                with db.db() as conn:
                    scan, _ = attachments.coverage(conn, provider, folders(cfg))
                if not keys and not scan:
                    continue
                with mailbox.session(home, cfg) as client:
                    for key in keys:
                        archive_row(db, provider, key, client=client, cfg=cfg)
                    if scan and len(keys) < 10:
                        older_mail(db, client, cfg, scan[0])
            except Exception as exc:  # noqa: BLE001 - leave an unavailable account's queue intact
                log.warning("Mail archive paused (%s)", type(exc).__name__)
        else:
            for key in keys:
                archive_row(db, provider, key)


async def worker(db):
    while True:
        await asyncio.sleep(30)
        try:
            await asyncio.to_thread(process, db)
        except Exception as exc:  # noqa: BLE001 - isolate archive failures from the HTTP service
            log.warning("File archive pass incomplete (%s)", type(exc).__name__)


@asynccontextmanager
async def lifespan(app):
    task = asyncio.create_task(worker(app.state.store))
    try:
        yield
    finally:
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)


def recording(row: dict) -> bool:
    return row["meta"].get("media", {}).get("mime", "").lower().startswith(("audio/", "video/"))


async def telegram_bytes(db, client, peer, row):
    from datetime import datetime, timedelta

    from parallax.mail import identifier
    from parallax.sources import expires, telegram_row

    media = row["meta"].get("media", {})
    if peer is None or not 0 < (media.get("bytes") or 0) <= MAX_MEDIA:
        return None
    date = datetime.fromisoformat(row["date"])
    async for msg in client.iter_messages(
        peer, offset_date=date + timedelta(seconds=1), wait_time=1
    ):
        if msg.date and msg.date < date:
            return None
        if identifier("Telegram", peer, msg.id) != row["id"]:
            continue
        if expires(msg) or msg.chat_id != peer or not requested(db, row):
            return None
        fresh = telegram_row(msg, peer, row["title"])
        if not fresh or fresh["body"] != row["body"] or fresh["date"] != row["date"]:
            return None
        incoming = fresh["meta"].get("media") or {}
        if any(incoming.get(field) != media.get(field) for field in ("name", "mime", "bytes")):
            return None

        def bounded(received, total):
            if received > MAX_MEDIA or (total or 0) > MAX_MEDIA:
                raise ValueError("Media exceeds the download limit.")

        async with asyncio.timeout(90):
            return await msg.download_media(file=bytes, progress_callback=bounded)
    return None


async def telegram_pass(db, client, dialogs):
    """Only the owning watcher may fetch historical attachments. Check identity twice."""
    from telethon import errors

    home = db.path.parent
    if not setup.load(home)["complete"] or low_space(home):
        return
    with db.db() as conn:
        keys = files.pending(conn, "telegram", historical_telegram=True)
    for key in keys:
        row = db.get(key)
        if not row or not requested(db, row):
            continue
        meta = row["meta"]
        media = meta["media"]
        try:
            data = await telegram_bytes(db, client, dialogs.get(meta["chat"]), row)
        except errors.FloodWaitError:
            raise
        except (errors.RPCError, OSError, ValueError):
            data = None
        with db.db() as conn:
            conn.execute("BEGIN IMMEDIATE")
            if (
                not files.enabled(conn, "telegram", row["date"])
                or low_space(home)
                or not files.current(conn, "telegram", row)
            ):
                continue
            if data and len(data) == media["bytes"]:
                files.attach(conn, home, key, 0, data=data, name=media["name"], mime=media["mime"])
                files.finish(conn, key)
            else:
                files.finish(conn, key, gap=True)
        await asyncio.sleep(1)


async def telegram_worker(db, client, dialogs):
    from telethon import errors

    while True:
        await asyncio.sleep(30)
        try:
            await telegram_pass(db, client, dialogs)
        except errors.FloodWaitError as exc:
            await asyncio.sleep(exc.seconds + 1)
        except Exception as exc:  # noqa: BLE001 - one archive pass cannot stop live delivery
            log.info("Telegram archive paused (%s)", type(exc).__name__)
