"""Provider address routing for fictional message senders and conversations."""

import sqlite3
from contextlib import closing
from datetime import UTC, datetime
from types import SimpleNamespace

from neonize.proto import Neonize_pb2 as wa
from telethon import types

from parallax import sources, tools
from parallax.store import Store

PHONE = "12025550103"
LID = "123456789012345"


def test_whatsapp_group_contact_has_no_direct_conversation_link(tmp_path):
    db = Store(tmp_path)
    with closing(sqlite3.connect(tmp_path / "whatsapp.db")) as conn:
        conn.executescript(f"""
            CREATE TABLE whatsmeow_device(jid,lid);
            INSERT INTO whatsmeow_device VALUES('owner:1@s.whatsapp.net','local:1@lid');
            CREATE TABLE whatsmeow_contacts(their_jid,full_name,push_name,business_name);
            CREATE TABLE whatsmeow_lid_map(lid,pn);
            INSERT INTO whatsmeow_lid_map VALUES('{LID}','{PHONE}');
            CREATE TABLE whatsmeow_message_secrets(chat_jid,message_id,sender_jid);
            INSERT INTO whatsmeow_message_secrets VALUES('team@g.us','original','{LID}@lid');
        """)

    def old(chat, mid, title, mine=False):
        return sources.record("WhatsApp", chat, mid, datetime.now(UTC), title, "Test", mine)

    group = old("team@g.us", "original", "Team")
    direct = old(LID + "@lid", "earlier", LID)
    outgoing = old(LID + "@lid", "mine", LID, True)
    unknown = old("123456789@lid", "other", "123456789")
    db.put([group, direct, outgoing, unknown])
    sources.refresh_whatsapp(db)
    sources.refresh_whatsapp(db)
    sender = db.get(group["id"])["meta"]
    assert sender["sender_phone"] == "+" + PHONE
    assert "conversation_phone" not in sender and sender["group"]
    direct = db.get(direct["id"])
    assert direct["meta"]["sender_phone"] == direct["meta"]["conversation_phone"] == "+" + PHONE
    assert LID not in direct["title"]
    mine = db.get(outgoing["id"])
    assert "sender_phone" not in mine["meta"] and mine["meta"]["conversation_phone"] == "+" + PHONE
    earlier, current = tools.chat_thread(db, mine, 0)
    assert earlier == direct and current == mine
    unknown = db.get(unknown["id"])
    assert unknown["title"] == "WhatsApp chat" and "sender_phone" not in unknown["meta"]
    [hit] = tools.messages(db, "WhatsApp", PHONE + " Team", None, None, 10)
    assert tools.brief(hit)["sender_phone"] == "+" + PHONE


def test_whatsapp_only_uses_an_explicit_phone_jid():
    event = wa.Message()
    source = event.Info.MessageSource
    source.Chat.User, source.Chat.Server = "123456789", "g.us"
    source.Sender.User, source.Sender.Server = LID, "lid"
    event.Info.ID, event.Info.Timestamp = "abc", 1800000000
    event.Message.conversation = "Hi"
    assert "sender_phone" not in sources.live_message(event)["meta"]
    source.SenderAlt.User, source.SenderAlt.Server = PHONE, "s.whatsapp.net"
    group = sources.live_message(event)
    assert group["meta"]["sender_phone"] == "+" + PHONE
    assert "conversation_phone" not in group["meta"]
    source.IsFromMe = True
    assert "sender_phone" not in sources.live_message(event)["meta"]
    source.Chat.User, source.Chat.Server = PHONE, "s.whatsapp.net"
    direct = sources.live_message(event)
    sources.identify_whatsapp(direct, ({}, {direct["meta"]["chat"]}))
    assert direct["meta"]["self_chat"] and "conversation_phone" not in direct["meta"]


def test_telegram_uses_group_link_and_individual_sender():
    sender = types.User(id=4, first_name="Fictional", phone=PHONE)
    msg = SimpleNamespace(
        id=3,
        date=datetime.now(UTC),
        message="Hi",
        sender=sender,
        media=None,
        ttl_period=None,
        out=False,
        reply_to_msg_id=None,
    )
    routing = sources.telegram_chat(SimpleNamespace(username="example_group"))
    meta = sources.telegram_row(msg, -123, "Team", routing)["meta"]
    assert meta["group"] and meta["conversation_username"] == "example_group"
    assert meta["sender_phone"] == "+" + PHONE and "conversation_phone" not in meta
    sender.phone = None
    assert "sender_phone" not in sources.telegram_row(msg, -123, "Team", routing)["meta"]


async def test_telegram_direct_repair_respects_phone_visibility(tmp_path):
    db = Store(tmp_path)
    direct = types.User(id=10, first_name="Fictional", phone=PHONE)
    dialog = SimpleNamespace(id=direct.id, entity=direct, name="Fictional", is_user=True)
    now = datetime.now(UTC)
    incoming = sources.record("Telegram", direct.id, 1, now, "Person", "Hi", False)
    outgoing = sources.record("Telegram", direct.id, 2, now, "Person", "Hi", True)
    db.put([incoming, outgoing])

    async def empty(*args, **kwargs):
        for msg in ():
            yield msg

    client = SimpleNamespace(iter_messages=empty)
    await sources.import_dialog(db, client, dialog, now, "all", None)
    assert db.get(incoming["id"])["meta"]["group"] is False
    assert db.get(incoming["id"])["meta"]["sender_phone"] == "+" + PHONE
    assert "sender_phone" not in db.get(outgoing["id"])["meta"]
    assert db.get(outgoing["id"])["meta"]["conversation_phone"] == "+" + PHONE
    direct.phone = None
    await sources.import_dialog(db, client, dialog, now, "all", None)
    assert "sender_phone" not in db.get(incoming["id"])["meta"]
    assert "conversation_phone" not in db.get(outgoing["id"])["meta"]


def test_new_group_member_can_arrive_after_first_directory_snapshot():
    meta = {"participant": "member", "group": True}
    initial = ({"member": (None, "Someone", None)}, set())
    assert sources.missing_sender(meta, initial)
    assert not sources.missing_sender(meta | {"outgoing": True}, initial)
    assert not sources.missing_sender(meta | {"sender_phone": "+" + PHONE}, initial)
    assert not sources.missing_sender(meta, ({"member": (None, "Someone", "+" + PHONE)}, set()))
