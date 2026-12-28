"""Fictional linked-device identities. No application account or network required."""

import asyncio
import hashlib
import io
import sqlite3
from contextlib import closing
from datetime import UTC, datetime

import pytest
from neonize.proto import Neonize_pb2 as wa
from PIL import Image

from parallax import setup_workers, sources, tools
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
    result = tools.search(tmp_path, db, "ANDRÉ hiking lake", source="whatsapp")
    assert result["sync"]["whatsapp"]["history_available"]["messages"] == 5
    [found] = result["items"]
    assert found["title"] == "Hiking" and found["speaker"] == "André" and found["group"]
    assert found["contact_name"] == "Alex Example"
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
