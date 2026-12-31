"""Fictional dialogs exercising the authenticated watcher's read-only request surface."""

import asyncio
from datetime import UTC, datetime
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from telethon import events, functions, types, utils

from parallax import chat_unread, conversations, pair, sources, tools_files
from parallax.database.settings import save as save_settings
from parallax.mail import identifier
from parallax.store import Store
from parallax.telegram_deletions import TelegramDeletions

CHANNEL = utils.get_peer_id(types.PeerChannel(77))


def dialog(peer, *, archived=False, deleted=False, unread=2):
    entity = types.User(peer, deleted=deleted) if peer > 0 else types.ChatEmpty(-peer)
    raw = types.Dialog(
        types.PeerUser(peer) if peer > 0 else types.PeerChat(-peer),
        12,
        10,
        0,
        unread,
        0,
        0,
        0,
        types.PeerNotifySettings(),
        folder_id=1 if archived else None,
    )
    return SimpleNamespace(id=peer, is_user=peer > 0, entity=entity, name="Example", dialog=raw)


def message(peer, mid, **changes):
    item = sources.record("Telegram", peer, mid, datetime.now(UTC), "Example", "Hello", False)
    item["meta"].update(group=peer < 0, **changes)
    return item


class Telegram:
    def __init__(self, dialogs):
        self.dialogs = dialogs
        self.handlers = {}
        self.lookups = []

    def add_event_handler(self, callback, builder):
        self.handlers[type(builder)] = callback

    async def connect(self):
        pass

    async def disconnect(self):
        pass

    async def is_user_authorized(self):
        return True

    async def iter_dialogs(self, **kwargs):
        for item in self.dialogs:
            yield item

    async def iter_messages(self, *args, **kwargs):
        for msg in ():
            yield msg

    async def get_input_entity(self, peer):
        return types.InputPeerUser(peer, 0)

    async def __call__(self, request):
        assert isinstance(request, functions.messages.GetPeerDialogsRequest)
        requested = {item.peer.user_id for item in request.peers}
        self.lookups.append(requested)
        matches = [d for d in self.dialogs if d.id in requested]
        return SimpleNamespace(
            dialogs=[d.dialog for d in matches], users=[d.entity for d in matches]
        )


@pytest.fixture
def directory(tmp_path):
    db = Store(tmp_path)
    save_settings(tmp_path, {"history": "all"})
    app = FastAPI()
    conversations.install(app, db)
    with TestClient(app) as client:
        yield db, client


async def test_directory_keeps_archives_and_search_but_omits_archived_deleted_users(
    directory, monkeypatch
):
    db, client = directory
    fake = Telegram(
        [
            dialog(1, archived=True, deleted=True),
            dialog(2, archived=True),
            dialog(3, deleted=True),
            dialog(-4, archived=True),
        ]
    )
    phone = "+12025550111"
    fake.dialogs[0].entity.phone = phone
    hidden = message(1, 12, conversation_phone=phone)
    hidden["body"] = "Fictional offer"
    other = sources.record("WhatsApp", "a", 1, datetime.now(UTC), "Example", "Hi", False)
    other["meta"].update(group=False, conversation_phone=phone)
    db.put([message(1, 11), hidden, other, message(2, 14), message(3, 15), message(-4, 16)])
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    path = "/v1/conversations"

    async def listen():
        assert client.get(path + "/unread").json() == {"chats": 3}
        rows = client.get(path).json()
        assert len(rows) == 4
        assert all(len(r["sources"]) == 1 for r in rows)
        assert next(r for r in rows if r["sources"] == ["WhatsApp"])["unread"] is None
        assert len(client.get(path, params={"source": "Telegram"}).json()) == 3
        assert len(client.get(path + "/" + hidden["meta"]["chat"]).json()) == 2
        assert (
            client.get(path + "/search", params={"q": "Fictional offer"}).json()[0]["id"]
            == hidden["id"]
        )
        fake.dialogs[0] = dialog(1, deleted=True)
        await fake.handlers[events.Raw](
            types.UpdateFolderPeers([types.FolderPeer(types.PeerUser(1), 0)], 1, 1)
        )
        async with asyncio.timeout(4):
            while not fake.lookups:
                await asyncio.sleep(0.05)
        assert fake.lookups == [{1}]
        assert client.get(path + "/unread").json() == {"chats": 4}
        assert len(client.get(path, params={"source": "Telegram"}).json()) == 4

    fake.run_until_disconnected = listen
    with pytest.raises(ConnectionError, match="Telegram disconnected"):
        await sources.read_telegram(db, watch=True)
    assert db.get(hidden["id"])["body"] == "Fictional offer"


async def test_recheck_hidden_and_missed_events_without_deleting_cached_history(directory):
    db, client = directory
    db.status("Telegram", 2, "Receiving")
    rows = [message(1, 10), message(2, 11)]
    db.put(rows)
    watcher = chat_unread.TelegramUnread(db)
    for peer in (1, 2):
        d = dialog(peer)
        watcher.snapshot(peer, d.dialog, d.entity)
    fake = Telegram([dialog(1, archived=True, deleted=True)])
    await watcher.lookup(fake, watcher.recheck.copy())
    assert fake.lookups == [{1, 2}]
    assert client.get("/v1/conversations/unread").json() == {"chats": 0}
    assert len(list(conversations.directory(db, "Telegram"))) == 1
    assert all(db.get(r["id"]) for r in rows)
    assert watcher.recheck == {1}
    fake.dialogs = [dialog(1, archived=True)]
    await watcher.lookup(fake, watcher.recheck.copy())
    assert len(list(conversations.directory(db, "Telegram"))) == 2
    assert client.get("/v1/conversations/unread").json() == {"chats": 1}
    assert watcher.recheck == {1}


async def test_actual_peerless_and_channel_events_are_separate_and_remove_export(
    directory, monkeypatch
):
    db, client = directory
    fake = Telegram([dialog(1), dialog(-2)])
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    media = tools_files.export(db.path.parent, b"image", "example.jpg", "image/jpeg")
    direct = message(1, 41, media=media)
    group = message(-2, 42)
    keep = message(1, 39)
    channel = message(CHANNEL, 41)
    db.put([direct, group, keep, channel])

    async def listen():
        remove = fake.handlers[events.MessageDeleted]
        assert client.get("/v1/conversations/unread").json() == {"chats": 2}
        await remove(events.MessageDeleted.build(types.UpdateDeleteMessages([41, 42, 999], 1, 1)))
        assert not db.get(direct["id"]) and not db.get(group["id"])
        assert not (db.path.parent / "workspace" / media["path"]).exists()
        assert db.get(keep["id"]) and db.get(channel["id"])
        assert client.get("/v1/conversations/unread").json() == {"chats": 0}
        await remove(events.MessageDeleted.build(types.UpdateDeleteChannelMessages(77, [41], 1, 1)))
        assert not db.get(channel["id"])
        assert db.get(keep["id"])

    fake.run_until_disconnected = listen
    with pytest.raises(ConnectionError, match="Telegram disconnected"):
        await sources.read_telegram(db, watch=True)


async def test_ambiguous_event_and_deletion_during_download(directory):
    db, _ = directory
    dialogs = {identifier("Telegram", p): p for p in (1, 2, CHANNEL)}
    watcher = chat_unread.TelegramUnread(db)
    changes = TelegramDeletions(db, dialogs, watcher)
    changes.loaded()
    first, second = message(1, 9), message(2, 9)
    db.put([first, second])
    changes.remove(None, [9])
    assert db.get(first["id"]) and db.get(second["id"]) and not watcher.pending

    async def download(file):
        changes.remove(None, [12])
        return b"data"

    row = message(1, 12, media=sources.media("fiction.txt", "text/plain", 4), speaker="Example")
    with changes.delivery(1, 12):
        await sources.telegram_live(
            db, SimpleNamespace(id=12, download_media=download), row, deletions=changes, peer=1
        )
    assert not db.get(row["id"])
    assert not list((db.path.parent / "workspace").rglob("*.txt"))
    assert watcher.pending == {1} and not changes.removed


async def test_periodic_lookup_preserves_newer_change_and_rechecks_without_events(
    directory, monkeypatch
):
    db, _ = directory
    db.status("Telegram", 1, "Receiving")
    db.put([message(9, 12)])
    watcher = chat_unread.TelegramUnread(db)
    initial = dialog(9, unread=1)
    watcher.snapshot(9, initial.dialog, initial.entity)
    assert list(conversations.directory(db, "Telegram", unread_only=True))
    fake = Telegram([dialog(9, unread=0)])
    monkeypatch.setattr(chat_unread, "RECHECK_SECONDS", 0.05)
    task = asyncio.create_task(watcher.refresh(fake))
    try:
        async with asyncio.timeout(4):
            while not fake.lookups:
                await asyncio.sleep(0.05)
        assert fake.lookups == [{9}]
        assert not list(conversations.directory(db, "Telegram", unread_only=True))
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    watcher.changed(9)
    watcher.snapshot(9, initial.dialog, initial.entity)
    assert not list(conversations.directory(db, "Telegram", unread_only=True))


async def test_deleted_rows_do_not_reappear_when_history_is_flushed(directory, monkeypatch):
    db, _ = directory
    item = dialog(99)
    fake = Telegram([item])
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    prior = message(99, 4)
    db.put([prior])

    async def load(**options):
        await fake.handlers[events.MessageDeleted](
            events.MessageDeleted.build(types.UpdateDeleteMessages([4], 1, 1))
        )
        yield item

    async def scan(*args, **kwargs):
        yield SimpleNamespace(
            id=5,
            date=datetime.now(UTC),
            message="example",
            out=False,
            sender=item.entity,
            ttl_period=None,
            media=None,
            reply_to_msg_id=None,
        )
        await fake.handlers[events.MessageDeleted](
            events.MessageDeleted.build(types.UpdateDeleteMessages([5], 2, 1))
        )

    async def listen():
        assert not db.get(prior["id"])
        assert not db.get(identifier("Telegram", 99, 5))
        assert not list(conversations.directory(db, "Telegram"))

    fake.iter_dialogs = load
    fake.iter_messages = scan
    fake.run_until_disconnected = listen
    with pytest.raises(ConnectionError, match="Telegram disconnected"):
        await sources.read_telegram(db, watch=True)
