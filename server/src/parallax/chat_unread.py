"""Observe provider read state without sending acknowledgements or counting local history."""

import asyncio
import logging
from datetime import UTC, datetime, timedelta

from .mail import identifier

# The account's history preferences are removed on disconnect.
RECHECK_SECONDS = 240


def reset(db, source):
    with db.db() as conn:
        conn.execute("UPDATE conversation_state SET unread=NULL WHERE source=?", (source,))


def store(db, source, changes):
    """Only positive counts and explicit unread marks (0) are persisted."""
    with db.db() as conn:
        for peer, count, marked in changes:
            _store(conn, source, peer, count, marked)


def _store(conn, source, peer, count, marked):
    key = identifier(source, peer)
    if type(count) is int and 0 < count < 2**31:
        value = count
    elif marked:
        value = 0
    else:
        conn.execute(
            "UPDATE conversation_state SET unread=NULL WHERE source=? AND chat_id=?", (source, key)
        )
        return
    conn.execute(
        """INSERT INTO conversation_state(source,chat_id,unread) VALUES(?,?,?)
        ON CONFLICT(source,chat_id) DO UPDATE SET unread=excluded.unread""",
        (source, key, value),
    )


def current(conn):
    # A stopped watcher cannot invalidate its last positive count.
    limit = (datetime.now(UTC) - timedelta(minutes=10)).isoformat()
    return {
        row[0]: int(row[1])
        for row in conn.execute(
            """SELECT chat_id, unread FROM conversation_state JOIN sync USING(source)
               WHERE source IN ('Telegram','WhatsApp') AND unread IS NOT NULL AND status='Receiving' AND last>=?""",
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
    """Coalesce updates and recheck positive or hidden dialogs if an event is missed."""

    def __init__(self, db):
        self.db = db
        self.pending = set()
        self.recheck = set()
        self.ready = asyncio.Event()

    def changed(self, peer):
        if peer is not None:
            store(self.db, "Telegram", [(peer, None, False)])
            self.pending.add(peer)
            self.ready.set()

    def snapshot(self, peer, dialog, user, *, watch=True):
        from telethon import types

        if peer in self.pending:
            return  # a newer event arrived while this snapshot was in flight
        count = getattr(dialog, "unread_count", None)
        marked = getattr(dialog, "unread_mark", False)
        archived = getattr(dialog, "folder_id", None) == 1
        key = identifier("Telegram", peer)
        with self.db.db() as conn:
            # A missing user in a partial response is not evidence either way.
            direct = archived and peer > 0
            if direct and (not isinstance(user, types.User) or user.id != peer):
                hidden = bool(
                    conn.execute(
                        "SELECT 1 FROM conversation_state WHERE source='Telegram' AND hidden AND chat_id=?",
                        (key,),
                    ).fetchone()
                )
            else:
                hidden = direct and user.deleted and not user.is_self
                conn.execute(
                    """INSERT INTO conversation_state(source,chat_id,hidden) VALUES('Telegram',?,?)
                    ON CONFLICT(source,chat_id) DO UPDATE SET hidden=excluded.hidden""",
                    (key, hidden),
                )
            if watch:
                _store(conn, "Telegram", peer, None if hidden else count, marked and not hidden)
        if count or marked or hidden:
            self.recheck.add(peer)
        else:
            self.recheck.discard(peer)

    async def lookup(self, client, peers):
        from telethon import functions, types, utils

        entries = {}
        for peer in peers:
            try:
                entries[peer] = types.InputDialogPeer(await client.get_input_entity(peer))
            except ValueError:
                continue
        found = set()
        if entries:
            result = await client(functions.messages.GetPeerDialogsRequest(list(entries.values())))
            users = {user.id: user for user in getattr(result, "users", ())}
            for dialog in result.dialogs:
                if isinstance(dialog, types.Dialog):
                    peer = utils.get_peer_id(dialog.peer)
                    if peer in entries:
                        found.add(peer)
                        self.snapshot(peer, dialog, users.get(peer))
        # A missing dialog invalidates an unread count, never its saved messages.
        missing = peers - found - self.pending
        if missing:
            store(self.db, "Telegram", [(peer, None, False) for peer in missing])
            self.recheck.difference_update(missing.intersection(entries))

    async def refresh(self, client):
        from telethon import errors

        loop = asyncio.get_running_loop()
        deadline = loop.time() + RECHECK_SECONDS
        while True:
            if loop.time() >= deadline:
                self.pending.update(self.recheck)
                deadline = loop.time() + RECHECK_SECONDS
            if not self.pending:
                try:
                    async with asyncio.timeout_at(deadline):
                        await self.ready.wait()
                except TimeoutError:
                    continue
            await asyncio.sleep(2)
            peers = set(list(self.pending)[:50])
            self.pending.difference_update(peers)
            if not self.pending:
                self.ready.clear()
            self.recheck.update(peers)
            try:
                await self.lookup(client, peers)
            except (errors.RPCError, OSError, ValueError) as error:
                store(self.db, "Telegram", [(peer, None, False) for peer in peers])
                logging.getLogger(__name__).info(
                    "Dialog counts unavailable (%s)", type(error).__name__
                )
                if isinstance(error, errors.FloodWaitError):
                    await asyncio.sleep(error.seconds + 1)
