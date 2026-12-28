"""Fictional linked accounts. No connector is started."""

from datetime import UTC, datetime
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient
from neonize.proto import Neonize_pb2 as wa
from telethon import types

from parallax import api, chat_unread, sources


@pytest.fixture
def library(tmp_path):
    app = api.make_app(tmp_path, "x" * 40)
    with TestClient(app, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        yield client, app.state.store


def row(source, peer, mid, **meta):
    item = sources.record(source, peer, mid, datetime.now(UTC), "Example", "Hello", False)
    item["meta"].update(meta)
    return item


def test_senders_remain_distinct_despite_matching_names(library):
    client, db = library
    group = row("WhatsApp", "club", 1, group=True, participant="a", speaker="Alex")
    direct = row("WhatsApp", "person", 6, group=False)
    db.put(
        [
            group,
            row("WhatsApp", "club", 2, group=True, participant="a", contact_name="Alex North"),
            row("WhatsApp", "club", 3, group=True, participant="b", speaker="Alex"),
            row("WhatsApp", "club", 4, group=True, speaker="Casey"),
            row("WhatsApp", "club", 5, group=True, outgoing=True, speaker="me"),
            direct,
        ]
    )
    path = "/v1/conversations/" + group["meta"]["chat"] + "/senders"
    data = client.get(path).json()
    assert data["names"] == ["Casey"]
    assert {x["id"]: x["name"] for x in data["people"]} == {"a": "Alex North", "b": "Alex"}
    assert client.get("/v1/conversations/" + direct["meta"]["chat"] + "/senders").status_code == 404


def test_telegram_stable_participant_without_a_phone():
    msg = SimpleNamespace(
        id=4,
        sender_id=11,
        date=datetime.now(UTC),
        message="Test",
        out=False,
        ttl_period=None,
        media=None,
        reply_to_msg_id=None,
        sender=types.User(id=11, first_name="Fictional"),
    )
    meta = sources.telegram_row(msg, -8, "Club")["meta"]
    assert meta["participant"] == sources.identifier("Telegram", 11)
    assert "sender_phone" not in meta


def test_unread_badges_never_mutate_provider_read_state(library):
    client, db = library
    phone = "+12025550107"
    db.put(
        [
            row("WhatsApp", "one", 1, group=False, conversation_phone=phone),
            row("Telegram", 2, 2, group=False, conversation_phone=phone),
            row("Telegram", -3, 3, group=True),
        ]
    )
    for service in ["WhatsApp", "Telegram"]:
        db.status(service, 1, "Receiving")
    chat_unread.store(db, "WhatsApp", [("one", 3, False)])
    chat_unread.store(db, "Telegram", [(2, 1, False), (-3, 0, True)])
    path = "/v1/conversations"
    assert client.get(path + "/unread").json() == {"chats": 2}
    group, pair = client.get(path).json()
    assert group["unread"] == 0 and pair["unread"] == 4
    assert len(client.get(path + "/" + pair["id"]).json()) == 2
    assert client.get(path + "/unread").json() == {"chats": 2}
    chat_unread.TelegramUnread(db).changed(-3)
    assert client.get(path + "/unread").json() == {"chats": 1}
    chat_unread.reset(db, "Telegram")
    db.stopped("WhatsApp", "test")
    assert client.get(path + "/unread").json() == {"chats": 0}


def test_whatsapp_older_pages_never_overwrite_unread_snapshot(library):
    client, db = library
    db.status("WhatsApp", 1, "Receiving")
    db.put([row("WhatsApp", "test@g.us", 1, group=True)])
    data = wa.HistorySync().Data
    data.syncType = data.RECENT
    chat = data.conversations.add()
    chat.ID, chat.unreadCount = "test@g.us", 3
    chat_unread.whatsapp_snapshot(db, data)
    data.syncType, chat.unreadCount = data.ON_DEMAND, 10
    chat_unread.whatsapp_snapshot(db, data)
    assert client.get("/v1/conversations").json()[0]["unread"] == 3
    data.syncType, chat.unreadCount = data.RECENT, 0
    chat_unread.whatsapp_snapshot(db, data)
    assert client.get("/v1/conversations").json()[0]["unread"] is None


async def test_telegram_refresh_batches_changes_without_acknowledging(library):
    import asyncio

    from telethon import functions

    client, db = library
    db.put([row("Telegram", 4, 9, group=False)])
    db.status("Telegram", 1, "Receiving")
    watcher = chat_unread.TelegramUnread(db)
    watcher.changed(4)
    watcher.changed(4)
    calls = []

    class ReadOnly:
        async def get_input_entity(self, peer):
            assert peer == 4
            return types.InputPeerUser(peer, 0)

        async def __call__(self, request):
            assert isinstance(request, functions.messages.GetPeerDialogsRequest)
            calls.append(len(request.peers))
            return SimpleNamespace(
                dialogs=[
                    types.Dialog(types.PeerUser(4), 9, 7, 0, 2, 0, 0, 0, types.PeerNotifySettings())
                ]
            )

    task = asyncio.create_task(watcher.refresh(ReadOnly()))
    try:
        async with asyncio.timeout(4):
            while not calls:
                await asyncio.sleep(0.05)
        assert calls == [1]
        assert client.get("/v1/conversations").json()[0]["unread"] == 2
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
