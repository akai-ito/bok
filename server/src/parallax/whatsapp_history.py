"""Ask the owner's existing linked phone for older pages. Never send a chat message."""

import asyncio
import json
import sqlite3
import traceback
from collections import deque
from contextlib import closing
from datetime import datetime
from typing import NamedTuple

import httpx
from neonize.client import NewClient
from neonize.proto.Neonize_pb2 import GetProfilePictureParams
from neonize.utils.jid import build_jid

from . import chat_images, setup, tools_files
from .mail import identifier

STATUS = "WhatsApp history"
PAGE_SIZE = 1000


def failure(exc):
    if isinstance(exc, sqlite3.OperationalError):
        frame = traceback.extract_tb(exc.__traceback__)[-1]
        return f"{getattr(exc, 'sqlite_errorname', 'SQLite')} at {frame.name} {frame.lineno}"
    return type(exc).__name__


class Anchor(NamedTuple):
    chat: str
    mid: str
    mine: bool
    timestamp: int


def remember(db, anchors):
    # Keep only one real provider cursor per conversation. No private routing
    # identifiers belong in library items, model payloads or logs.
    with db.db() as conn:
        for anchor in anchors:
            if not anchor.mid or not anchor.chat.endswith(("@s.whatsapp.net", "@lid", "@g.us")):
                continue
            conn.execute(
                """INSERT INTO whatsapp_cursors(chat_id,address,message_id,outgoing,timestamp) VALUES(?,?,?,?,?)
                ON CONFLICT(chat_id) DO UPDATE SET address=excluded.address, message_id=excluded.message_id,
                    outgoing=excluded.outgoing,timestamp=excluded.timestamp
                WHERE excluded.timestamp < whatsapp_cursors.timestamp""",
                (identifier("WhatsApp", anchor.chat), *anchor),
            )


def imported(db, data, entries):
    known = {row["id"] for row, _ in entries}
    if not known:
        return
    cursors = []
    for chat in data.conversations:
        candidates = [
            Anchor(
                chat.ID,
                m.key.ID,
                m.key.fromMe,
                int(m.messageTimestamp // (1000 if m.messageTimestamp > 10**11 else 1)),
            )
            for wrapper in chat.messages
            if (m := wrapper.message).key.ID and identifier("WhatsApp", chat.ID, m.key.ID) in known
        ]
        if candidates:
            cursors.append(min(candidates, key=lambda a: a.timestamp))
    remember(db, cursors)


def anchors(db):
    """Match the provider's routing metadata to exact, known records from this account."""
    path = db.path.parent / "whatsapp.db"
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as linked:
        ids = {
            identifier("WhatsApp", jid, mid): (jid, mid)
            for jid, mid in linked.execute(
                "SELECT chat_jid,message_id FROM whatsmeow_message_secrets"
            )
            if jid.endswith(("@s.whatsapp.net", "@lid", "@g.us"))
        }
    chats, latest, earliest, missing_media = set(), {}, {}, set()
    with db.db() as conn:
        for mid, date, meta in conn.execute(
            "SELECT id,date,meta FROM messages WHERE kind='message' AND source='WhatsApp' ORDER BY date DESC"
        ):
            fields = json.loads(meta)
            chats.add(fields["chat"])
            if mid not in ids:
                continue
            jid, message = ids[mid]
            if identifier("WhatsApp", jid) != fields["chat"]:
                continue
            item = Anchor(
                jid, message, fields["outgoing"], int(datetime.fromisoformat(date).timestamp())
            )
            latest.setdefault(jid, item)
            earliest[jid] = item
            if fields.get("media") and not fields["media"].get("path"):
                missing_media.add(jid)
    # A page immediately before a newer message can restore a previously lost file reference.
    plan = {j: latest[j] if j in missing_media else earliest[j] for j in latest}
    with db.db() as conn:
        for row in conn.execute(
            "SELECT address,message_id,outgoing,timestamp FROM whatsapp_cursors"
        ):
            cursor = Anchor(row[0], row[1], bool(row[2]), row[3])
            if identifier("WhatsApp", cursor.chat) in chats and (
                cursor.chat not in plan or cursor.timestamp <= plan[cursor.chat].timestamp
            ):
                plan[cursor.chat] = cursor
    return deque(plan.values()), len(chats)


class History:
    def __init__(self, home, db, client):
        self.home, self.db, self.client = home, db, client
        self.waiting = None
        self.files = asyncio.Semaphore(2)

    async def restore_files(self, entries):
        from . import archive
        from .database import files
        from .sources import download, history_cutoff, wa_content

        for row, payload in entries:
            if "media" not in row["meta"]:
                continue
            if archive.recording(row) and not archive.requested(self.db, row):
                continue
            async with self.files:
                config = setup.load(self.home)
                if (
                    not config["complete"]
                    or row["date"] < history_cutoff(config["history"]).isoformat()
                ):
                    continue
                stored = self.db.get(row["id"])
                if not stored or stored["body"] != row["body"]:
                    continue
                media = stored["meta"].get("media")
                if (
                    not media
                    or media.get("path")
                    or media["bytes"] != row["meta"]["media"]["bytes"]
                ):
                    continue
                await download(
                    self.home,
                    row,
                    lambda payload=payload: asyncio.to_thread(
                        self.client.download_any, wa_content(payload)
                    ),
                )
                # Never replace a live edit, metadata correction, or a file already saved.
                with self.db.db() as conn:
                    changed = conn.execute(
                        """UPDATE messages SET body=?,meta=json_set(meta,'$.media',json(?))
                        WHERE id=? AND body=? AND json_extract(meta,'$.media.path') IS NULL
                        AND json_extract(meta,'$.media.bytes')=?""",
                        (
                            row["body"],
                            json.dumps(row["meta"]["media"]),
                            row["id"],
                            stored["body"],
                            media["bytes"],
                        ),
                    ).rowcount
                    if changed and row["meta"]["media"].get("path"):
                        files.recovered(conn, row["id"])
                if not changed and (path := row["meta"]["media"].get("path")):
                    tools_files.remove_export(self.home, path)

    def received(self, data):
        if data.syncType != data.ON_DEMAND or not self.waiting:
            return
        anchor, future = self.waiting
        for chat in data.conversations:
            if chat.ID == anchor.chat and not future.done():
                future.set_result(chat)

    async def previous(self, anchor):
        user, server = anchor.chat.split("@")
        future = asyncio.get_running_loop().create_future()
        self.waiting = (anchor, future)
        try:
            await asyncio.to_thread(
                self.client.request_history_sync,
                build_jid(user, server),
                anchor.mid,
                anchor.mine,
                anchor.timestamp,
                PAGE_SIZE,
            )
            return await asyncio.wait_for(future, 90)
        finally:
            self.waiting = None

    async def recover(self, setting):
        from .sources import history_cutoff, instant

        if setting == "none":
            return
        cutoff = history_cutoff(setting)
        pending, total = await asyncio.to_thread(anchors, self.db)
        unanchored = total - len(pending)
        with self.db.db() as conn:
            completed = dict(conn.execute("SELECT chat_id,scope FROM whatsapp_history"))
        pending = deque(
            a for a in pending if completed.get(identifier("WhatsApp", a.chat)) != setting
        )
        done = total - unanchored - len(pending)
        retries = set()
        pages = unanswered = limited = consecutive_timeouts = largest = 0
        visited = set()
        while pending:
            config = setup.load(self.home)
            if not config["complete"] or config["history"] != setting:
                return
            anchor = pending.popleft()
            if anchor.timestamp < cutoff.timestamp():
                done += 1
                continue
            self.db.status(
                STATUS,
                pages,
                f"Loading earlier messages · {done}/{total} chats finished · {pages} batches · largest {largest}",
            )
            try:
                chat = await self.previous(anchor)
            except TimeoutError:
                if anchor in retries:
                    unanswered += 1
                else:
                    retries.add(anchor)
                    pending.append(anchor)
                consecutive_timeouts += 1
                if consecutive_timeouts >= 3 and pending:
                    self.db.status(
                        STATUS,
                        pages,
                        "Phone did not answer. Open WhatsApp. Continuing in 10 minutes.",
                    )
                    await asyncio.sleep(600)
                    consecutive_timeouts = 0
                continue
            consecutive_timeouts = 0
            pages += 1
            largest = max(largest, len(chat.messages))
            visited.add((anchor.chat, anchor.mid))
            end = chat.endOfHistoryTransferType
            older = [
                Anchor(chat.ID, m.key.ID, m.key.fromMe, when)
                for wrapper in chat.messages
                if (m := wrapper.message).key.ID
                and 0 < (when := int(instant(m.messageTimestamp).timestamp())) <= anchor.timestamp
                and (chat.ID, m.key.ID) not in visited
            ]
            oldest = min(older, key=lambda a: a.timestamp, default=None)
            if end == chat.COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS:
                limited += 1
            elif end == chat.COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY or (
                oldest and oldest.timestamp < cutoff.timestamp()
            ):
                done += 1
                chat_id = identifier("WhatsApp", anchor.chat)
                with self.db.db() as conn:
                    conn.execute(
                        "INSERT OR REPLACE INTO whatsapp_history(chat_id,scope) VALUES(?,?)",
                        (chat_id, setting),
                    )
            elif oldest and not chat.ephemeralExpiration:
                remember(self.db, [oldest])
                pending.append(oldest)
            else:
                limited += 1
            if pending:
                await asyncio.sleep(3)
        self.db.status(
            STATUS,
            pages,
            f"{done}/{total} chats finished · {pages} pages · {unanchored} without anchors · {limited} limited · {unanswered} unanswered",
        )

    async def run(self):
        # Let initial device history land before selecting anchors. Check for owner
        # changes without restarting the client or repeatedly requesting denied pages.
        await asyncio.sleep(6)
        with self.db.db() as conn:
            saved = conn.execute(
                "SELECT scope FROM history_scopes WHERE provider='whatsapp'"
            ).fetchone()
        previous = saved[0] if saved else None
        while True:
            try:
                cfg = setup.load(self.home)
                scope = cfg["history"] if cfg["complete"] else "none"
                if scope != previous:
                    previous = scope
                    if scope == "none":
                        self.db.status(STATUS, 0, "New activity only")
                    else:
                        await self.recover(scope)
                    if scope == "none" or setup.load(self.home)["history"] == scope:
                        with self.db.db() as conn:
                            conn.execute(
                                "INSERT OR REPLACE INTO history_scopes(provider,scope) VALUES('whatsapp',?)",
                                (scope,),
                            )
            except Exception as exc:  # noqa: BLE001 - never expose provider payloads or stop live delivery
                if getattr(exc, "sqlite_errorcode", None) in (
                    sqlite3.SQLITE_BUSY,
                    sqlite3.SQLITE_LOCKED,
                ):
                    previous = None
                self.db.stopped(STATUS, failure(exc))
            await asyncio.sleep(30)


class WatchClient:
    """Run Neonize's blocking client on a worker thread, forwarding events to Bok's loop."""

    def __init__(self, home, db):
        self.loop = asyncio.get_running_loop()
        self.client = NewClient(str(home / "whatsapp.db"))
        self.history = History(home, db, self.client)
        self.tasks = set()
        self.closed = False

    def handler(self, callback):
        def finished(task):
            self.tasks.discard(task)
            if not task.cancelled() and (error := task.exception()):
                source = STATUS if callback.__name__ == "history" else "WhatsApp"
                self.history.db.stopped(source, failure(error))

        def schedule(*args):
            if not self.closed:
                task = asyncio.create_task(callback(*args))
                self.tasks.add(task)
                task.add_done_callback(finished)

        return lambda *args: self.loop.call_soon_threadsafe(schedule, *args)

    def event(self, kind):
        return lambda callback: self.client.event(kind)(self.handler(callback))

    def qr(self, callback):
        self.client.event.qr(self.handler(callback))
        return callback

    @property
    def is_connected(self):
        return self.client.is_connected

    async def photos(self):
        async def peers():
            entries, _ = await asyncio.to_thread(anchors, self.history.db)
            return {identifier("WhatsApp", entry.chat): entry.chat for entry in entries}

        async with httpx.AsyncClient(timeout=8, follow_redirects=False) as web:

            async def fetch(chat):
                jid = build_jid(*chat.split("@"))
                photo = await asyncio.to_thread(
                    self.client.get_profile_picture, jid, GetProfilePictureParams(Preview=True)
                )
                url = httpx.URL(photo.URL)
                if url.scheme != "https" or not url.host.endswith(
                    (".whatsapp.net", ".whatsapp.com")
                ):
                    return None
                async with web.stream("GET", url) as response:
                    response.raise_for_status()
                    data = bytearray()
                    async for block in response.aiter_bytes():
                        if len(data) + len(block) > chat_images.MAX_PICTURE:
                            return None
                        data.extend(block)
                    return data

            await chat_images.refresh(self.history.db, "WhatsApp", peers, fetch)

    async def download_any(self, message):
        return await asyncio.to_thread(self.client.download_any, message)

    async def connect(self):
        return asyncio.create_task(asyncio.to_thread(self.client.connect))

    async def disconnect(self):
        self.closed = True
        for task in self.tasks:
            task.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)
        await asyncio.to_thread(self.client.stop)
