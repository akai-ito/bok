"""Observe provider read state without sending acknowledgements or counting local history."""

import asyncio
import logging
from datetime import UTC, datetime, timedelta

from .mail import identifier


def reset(db, source):
    with db.db() as conn:
        conn.execute("DELETE FROM preferences WHERE key GLOB ?", (source + ".unread.*",))


def store(db, source, changes):
    """Only positive counts and explicit unread marks (0) are persisted."""
    with db.db() as conn:
        for peer, count, marked in changes:
            key = source + ".unread." + identifier(source, peer)
            if type(count) is int and 0 < count < 2**31:
                value = count
            elif marked:
                value = 0
            else:
                conn.execute("DELETE FROM preferences WHERE key=?", (key,))
                continue
            conn.execute("INSERT OR REPLACE INTO preferences VALUES(?,?)", (key, str(value)))


def current(conn):
    # A stopped watcher cannot invalidate its last positive count.
    limit = (datetime.now(UTC) - timedelta(minutes=10)).isoformat()
    return {
        row[0]: int(row[1])
        for row in conn.execute(
            """SELECT substr(key, length(source) + 9), value
               FROM preferences JOIN sync ON key GLOB source || '.unread.*'
               WHERE source IN ('Telegram','WhatsApp') AND status='Receiving' AND last>=?""",
            (limit,),
        )
    }


def whatsapp_snapshot(db, data):
    # A page of historical messages can contain old read state.
    if data.syncType in (data.INITIAL_BOOTSTRAP, data.RECENT, data.FULL):
        store(
            db,
            "WhatsApp",
            (
                (chat.ID, chat.unreadCount, chat.markedAsUnread)
                for chat in data.conversations
                if not chat.ephemeralExpiration
                and (chat.HasField("unreadCount") or chat.HasField("markedAsUnread"))
            ),
        )


class TelegramUnread:
    """Coalesce new-message, deletion and read events into read-only dialog lookups."""

    def __init__(self, db):
        self.db = db
        self.pending = set()
        self.ready = asyncio.Event()

    def changed(self, peer):
        if peer is not None:
            store(self.db, "Telegram", [(peer, None, False)])
            self.pending.add(peer)
            self.ready.set()

    async def refresh(self, client):
        from telethon import errors, functions, types, utils

        while True:
            await self.ready.wait()
            await asyncio.sleep(2)
            peers = list(self.pending)[:50]
            self.pending.difference_update(peers)
            if not self.pending:
                self.ready.clear()
            try:
                entries = []
                for peer in peers:
                    try:
                        entries.append(types.InputDialogPeer(await client.get_input_entity(peer)))
                    except ValueError:
                        continue
                if not entries:
                    continue
                result = await client(functions.messages.GetPeerDialogsRequest(entries))
                store(
                    self.db,
                    "Telegram",
                    (
                        (peer, dialog.unread_count, dialog.unread_mark)
                        for dialog in result.dialogs
                        if isinstance(dialog, types.Dialog)
                        and (peer := utils.get_peer_id(dialog.peer)) not in self.pending
                    ),
                )
            except errors.FloodWaitError as error:
                await asyncio.sleep(error.seconds + 1)
            except (errors.RPCError, OSError, ValueError) as error:
                logging.getLogger(__name__).info(
                    "Dialog counts unavailable (%s)", type(error).__name__
                )
