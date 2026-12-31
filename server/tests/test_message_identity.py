"""Fictional linked-device identities. No application account or network required."""

import asyncio
import hashlib
import io
import json
import sqlite3
from contextlib import closing
from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient
from neonize.proto import Neonize_pb2 as wa
from PIL import Image

from parallax import api, attention, setup, setup_workers, sources, tools
from parallax.store import Store

GROUP = "team@g.us"
FRIEND = "friend@lid"


def directory(tmp_path):
    with closing(sqlite3.connect(tmp_path / "whatsapp.db")) as conn:
        conn.executescript("""
            CREATE TABLE whatsmeow_device(jid,lid);
            INSERT INTO whatsmeow_device VALUES('owner:1@s.whatsapp.net','local:1@lid');
            CREATE TABLE whatsmeow_contacts(their_jid,full_name,push_name,business_name);
            INSERT INTO whatsmeow_contacts VALUES('friend@lid',NULL,'André',NULL);
            INSERT INTO whatsmeow_contacts VALUES('person@s.whatsapp.net','Alex Example',NULL,NULL);
            CREATE TABLE whatsmeow_lid_map(lid,pn);
            INSERT INTO whatsmeow_lid_map VALUES('friend','person');
            CREATE TABLE whatsmeow_message_secrets(chat_jid,message_id,sender_jid);
            INSERT INTO whatsmeow_message_secrets VALUES('team@g.us','original','friend@lid');
        """)


def message(chat, key, title, mine=False):
    return sources.record("WhatsApp", chat, key, datetime.now(UTC), title, "See you", mine)


def test_owner_direct_group_and_unknown_sender_are_distinct(tmp_path):
    directory(tmp_path)
    db = Store(tmp_path)
    setup_workers.queue_changes(db, True)
    group = message(GROUP, "original", "Hiking")
    group["meta"]["quote"] = "near lake"
    direct = message(FRIEND, "first", "old")
    mine = message("owner@s.whatsapp.net", "self", "old", True)
    unknown = message("unrelated@g.us", "original", "Chess")
    db.put([direct, mine, group, unknown])
    pending = message(FRIEND, "active", "keep", True)
    db.put([pending], live=True)
    sources.refresh_whatsapp(db)
    sources.refresh_whatsapp(db)
    assert db.get(pending["id"]) == pending
    assert db.get(unknown["id"]) == unknown
    assert tools.brief(unknown)["speaker"] == "unknown"
    direct = db.get(direct["id"])
    assert direct["title"] == "Alex Example" and direct["meta"]["speaker"] == "André"
    assert not direct["meta"]["group"]
    mine = db.get(mine["id"])
    assert mine["meta"]["self_chat"] and mine["meta"]["speaker"] == "me"
    assert mine["title"] == "Message yourself"
    db.status("WhatsApp", 5, "Receiving")
    assert not tools.search(tmp_path, db, "ANDRÉ hiking lake", source="whatsapp")["items"]
    result = tools.search(tmp_path, db, "ANDRÉ hiking", source="whatsapp")
    assert result["sync"]["whatsapp"]["history_available"]["messages"] == 5
    [found] = result["items"]
    assert found["title"] == "Hiking" and found["speaker"] == "André" and found["group"]
    assert found["contact_name"] == "Alex Example"
    assert found["in_reply_to"] == {"speaker": "unknown", "text": "near lake"}
    assert found["id"] == group["id"]
    assert tools.messages(db, "WhatsApp", "Alex Hiking", None, None, 5)[0]["id"] == group["id"]
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 1


def test_group_participant_comes_from_sender_and_never_group_name(tmp_path):
    directory(tmp_path)
    event = wa.Message()
    event.Info.MessageSource.Chat.User = "team"
    event.Info.MessageSource.Chat.Server = "g.us"
    event.Info.MessageSource.Sender.User = "friend"
    event.Info.MessageSource.Sender.Server = "lid"
    event.Info.ID = "arrival"
    event.Info.Timestamp = 1800000000
    event.Message.conversation = "Hello"
    item = sources.live_message(event)
    sources.identify_whatsapp(item, sources.wa_directory(tmp_path))
    assert item["meta"]["speaker"] == "André" and item["meta"]["group"]
    data = wa.HistorySync()
    chat = data.Data.conversations.add()
    chat.ID, chat.name = GROUP, "Team"
    data.Data.pushnames.add(ID=GROUP, pushname="Team")
    msg = chat.messages.add().message
    msg.key.ID = "older"
    msg.messageTimestamp = 1800000000
    msg.message.conversation = "Welcome"
    [item] = sources.history_messages(data)
    assert "speaker" not in item["meta"]
    msg.key.participant = FRIEND
    [item] = sources.history_messages(data)
    sources.identify_whatsapp(item, sources.wa_directory(tmp_path))
    assert item["meta"]["speaker"] == "André" and item["title"] == "Team"


async def test_photo_match_does_not_invent_sender_for_self_chat(tmp_path):
    db = Store(tmp_path)
    picture = Image.new("L", (9, 8))
    picture.putdata([240, 5, 220, 4, 35, 57, 51, 175, 8] * 8)
    data = io.BytesIO()
    picture.save(data, format="PNG")
    raw = data.getvalue()
    event = wa.Message()
    event.Message.imageMessage.fileSHA256 = hashlib.sha256(raw).digest()
    event.Message.imageMessage.mimetype = "image/png"
    event.Message.imageMessage.JPEGThumbnail = raw
    event.Message.imageMessage.fileLength = len(raw)
    original = sources.wa_item(GROUP, "original", 1800000000, "Team", event.Message, False, "Alex")
    event.Message.imageMessage.fileSHA256 = b""
    similar = sources.wa_item(GROUP, "similar", 1800000001, "Team", event.Message, False, "Jamie")
    own = sources.wa_item("owner@lid", "self", 1800000002, "Message yourself", event.Message, True)
    await sources.download(tmp_path, own, lambda: asyncio.sleep(0, result=raw))
    db.put([own, original, similar])
    result = tools.open_item(tmp_path, db, own["id"])
    assert result["speaker"] == "me" and result["media"]["path"]
    assert "sha256" not in result["media"]
    exact, possible = result["media_matches"]["items"]
    assert exact["speaker"] == "Alex" and exact["match"] == "Same file"
    assert possible["speaker"] == "Jamie" and "Possible" in possible["match"]
    assert "path" not in exact["media"]
    assert tools.messages(db, "WhatsApp", "Alex image", None, None, 1)[0]["id"] == original["id"]


@pytest.mark.parametrize("ok", [True, False])
async def test_quiet_watcher_updates_only_on_confirmed_connection(tmp_path, monkeypatch, ok):
    db = Store(tmp_path)
    db.status("WhatsApp", 0, "Receiving")
    with db.db() as conn:
        conn.execute("UPDATE sync SET last='2001-01-01'")
    answers = iter([(set(), set()), ({1}, set())])

    async def wait(*args, **kwargs):
        return next(answers)

    monkeypatch.setattr(asyncio, "wait", wait)
    if ok:
        await sources.monitor_connection(db, "WhatsApp", [], lambda: ok)
    else:
        with pytest.raises(ConnectionError):
            await sources.monitor_connection(db, "WhatsApp", [], lambda: ok)
    assert (db.statuses()[0]["last"] != "2001-01-01") is ok


@pytest.mark.parametrize(
    "service,session", [("Telegram", "telegram.session"), ("WhatsApp", "whatsapp.db")]
)
def test_quote_does_not_transfer_an_interest_to_another_speaker(tmp_path, service, session):
    db = Store(tmp_path)
    (tmp_path / session).touch()
    db.status(service, 3, "Receiving")
    now = datetime.now(UTC)
    original = sources.record(service, GROUP, 1, now, "Team", "I enjoy archery", False)
    original["meta"].update(group=True, speaker="Alex")
    reply = sources.record(service, GROUP, 2, now, "Team", "Interesting", False)
    reply["meta"].update(group=True, speaker="Morgan", reply=original["id"], quote=original["body"])
    latest = sources.record(service, GROUP, 3, now, "Team", "Thanks", True)
    latest["meta"].update(group=True, reply=reply["id"], quote=reply["body"])
    db.put([original, reply, latest])

    def search(query):
        return tools.search(tmp_path, db, query, source=service.lower())["items"]

    assert [item["id"] for item in search("archery")] == [original["id"]]
    assert not search("Morgan archery")
    assert tools.library_search(tmp_path, db, "archery", "message", 10, 0) == [original]
    [hit] = search("Morgan")
    opened = tools.open_item(tmp_path, db, reply["id"])
    _, nearby, last = tools.open_item(tmp_path, db, latest["id"], thread=True)["items"]
    for item in (hit, opened, nearby, attention.excerpt(db, reply, 500)):
        assert (item["speaker"], item["body"]) == ("Morgan", "Interesting")
        assert item["reply"] == original["id"] and "quote" not in item
        assert item["in_reply_to"] == {"speaker": "Alex", "text": "I enjoy archery"}
    assert last["speaker"] == "me" and last["in_reply_to"]["speaker"] == "Morgan"


def test_attachment_separates_quotes_and_rejects_another_chats_reply_id(tmp_path, fake_model):
    setup.auth.save(tmp_path / "setup.json", setup.DEFAULTS | {"complete": True})
    docs = []

    async def respond(mode, task, prompt, **kwargs):
        docs.extend(json.loads(prompt.splitlines()[-1])["sources"])
        yield {"type": "delta", "text": "Test."}

    fake_model(respond)
    app = api.make_app(tmp_path, "x" * 40)
    other = message("another@g.us", "external", "Other")
    other["body"] = "Unrelated information"
    other["meta"]["speaker"] = "Jordan"
    earlier = message(GROUP, "first", "Team")
    earlier["meta"].update(speaker="Morgan", group=True, reply=other["id"], quote="I enjoy archery")
    attached = message(GROUP, "last", "Team", mine=True)
    attached["meta"].update(group=True, reply=earlier["id"], quote=earlier["body"])
    app.state.store.put([other, earlier, attached])
    with TestClient(app, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        assert client.get("/v1/conversations/search?q=archery").json() == []
        answer = client.post(
            "/v1/chat", json={"question": "Who said that?", "attach": [attached["id"]]}
        )
        assert answer.status_code == 200
    [doc] = docs
    assert doc["speaker"] == "me" and "quote" not in doc
    assert doc["in_reply_to"] == {"speaker": "Morgan", "text": earlier["body"]}
    [entry] = doc["earlier"]
    assert entry["speaker"] == "Morgan" and "quote" not in entry and "reply" not in entry
    assert entry["in_reply_to"] == {"speaker": "unknown", "text": "I enjoy archery"}
    assert "Jordan" not in str(doc) and other["body"] not in str(doc)
