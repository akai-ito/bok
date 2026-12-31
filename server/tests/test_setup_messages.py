"""Tests use synthetic provider events and no external connections."""

import asyncio
import json
from datetime import UTC, datetime, timedelta
from types import SimpleNamespace

import pytest
from neonize.aioze import client as wa_client
from neonize.aioze.events import ConnectedEv, HistorySyncEv, MessageEv
from neonize.proto import Neonize_pb2 as wa
from telethon import events, types

from parallax import mail, pair, setup_auth, setup_workers, sources, tools_files
from parallax.store import Store


def message(mid=1, days=0, **fields):
    values = {
        "id": mid,
        "date": datetime.now(UTC) - timedelta(days=days),
        "sender": types.User(id=123, first_name="Alex", last_name="Example"),
        "sender_id": 123,
        "ttl_period": None,
        "media": None,
        "message": "Message",
        "out": False,
        "reply_to_msg_id": None,
        "reply_to": None,
        "sticker": None,
    }
    return SimpleNamespace(**(values | fields))


class Telegram:
    def __init__(self, history):
        self.history = history
        self.calls = []
        self.handlers = {}

    def add_event_handler(self, callback, event):
        self.handlers[type(event)] = callback

    async def connect(self):
        pass

    async def disconnect(self):
        pass

    async def is_user_authorized(self):
        return True

    async def iter_dialogs(self, **kwargs):
        yield SimpleNamespace(id=10, entity="chat", name="Conversation", is_user=False)

    async def iter_messages(self, entity, limit, min_id):
        self.calls.append((entity, limit, min_id))
        for msg in self.history:
            if msg.id > min_id:
                yield msg


@pytest.mark.parametrize(
    ("choice", "expected"), [("all", 304), ("365", 303), ("90", 302), ("none", 0)]
)
async def test_telegram_history_range_and_resume(tmp_path, monkeypatch, choice, expected):
    setup_auth.save(tmp_path / "setup.json", {"history": choice})
    db = Store(tmp_path)
    setup_workers.queue_changes(db, True)
    history = [message(i) for i in range(305, 5, -1)]
    history += [
        message(5, 1, ttl_period=30),
        message(4, 2, reply_to_msg_id=3, reply_to=SimpleNamespace(quote_text="Earlier")),
        message(3, 89, out=True),
        message(2, 100),
        message(1, 400),
    ]
    fake = Telegram(history)
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    await sources.read_telegram(db)
    assert db.statuses()[0]["status"] == "History imported"
    assert db.statuses()[0]["count"] == expected
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()
    if choice == "none":
        assert not fake.calls
        return
    assert fake.calls == [("chat", None, 0)]
    meta = db.get(mail.identifier("Telegram", 10, 4))["meta"]
    assert meta["speaker"] == "Alex Example" and meta["quote"] == "Earlier"
    assert meta["reply"] == mail.identifier("Telegram", 10, 3)
    assert db.get(meta["reply"])["meta"]["speaker"] == "me"
    assert not db.get(mail.identifier("Telegram", 10, 5))
    await sources.read_telegram(db)
    assert fake.calls[-1] == ("chat", None, 305)
    assert db.statuses()[0]["count"] == expected


async def test_live_telegram_media_and_out_of_window_quote(tmp_path, monkeypatch):
    db = Store(tmp_path)
    setup_workers.queue_changes(db, True)
    fake = Telegram([])
    payload = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:Example\nEND:VEVENT\nEND:VCALENDAR"

    async def original():
        return message(message="Previous appointment")

    async def download(file):
        assert file is bytes
        return payload

    async def chat():
        return types.User(id=123, first_name="Alex")

    live = message(
        2,
        media=types.MessageMediaDocument(),
        reply_to_msg_id=1,
        file=SimpleNamespace(name="event.ics", size=len(payload), mime_type="text/calendar"),
        message="",
        get_reply_message=original,
        download_media=download,
    )

    async def listen():
        assert db.statuses()[0]["status"] == "Receiving"
        await fake.handlers[events.NewMessage](
            SimpleNamespace(message=live, get_chat=chat, chat_id=10)
        )
        assert db.get(mail.identifier("Telegram", 10, 2))
        live.media.ttl_seconds = 10
        live.id = 3
        await fake.handlers[events.NewMessage](
            SimpleNamespace(message=live, get_chat=chat, chat_id=10)
        )

    fake.run_until_disconnected = listen
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    with pytest.raises(ConnectionError, match="Telegram disconnected"):
        await sources.read_telegram(db, watch=True)
    row = db.get(mail.identifier("Telegram", 10, 2))
    assert row["meta"]["quote"] == "Previous appointment" and row["meta"]["invitation"]
    assert "SUMMARY:Example" in row["body"] and not db.get(mail.identifier("Telegram", 10, 3))
    path = row["meta"]["media"]["path"]
    assert tools_files.load(tmp_path, path, 1024) == payload
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 1
    setup_workers.forget_cache(db, "telegram", {})
    assert not (tmp_path / "workspace" / path).exists()


def incoming():
    live = wa.Message()
    live.Info.MessageSource.Chat.User = "synthetic"
    live.Info.MessageSource.Chat.Server = "example.invalid"
    live.Info.ID = "a"
    live.Info.Timestamp = 1800000060000
    live.Info.Pushname = "Alex"
    return live


def test_whatsapp_invitation_quote_and_ephemeral():
    live = incoming()
    event = live.Message.eventMessage
    event.name = "Workshop"
    event.location.name = "Studio"
    event.isCanceled = True
    event.startTime = 1800000060
    event.endTime = 1800000660
    event.contextInfo.stanzaID = "prior"
    event.contextInfo.quotedMessage.conversation = "Still coming?"
    row = sources.live_message(live)
    assert row["meta"]["quote"] == "Still coming?"
    assert row["meta"]["reply"] == mail.identifier("WhatsApp", "synthetic@example.invalid", "prior")
    assert row["meta"]["invitation"] and row["meta"]["speaker"] == "Alex"
    assert "Cancelled" in row["body"] and "Studio" in row["body"] and "End " in row["body"]
    event.contextInfo.expiration = 15
    assert not sources.live_message(live)
    other = incoming()
    other.Message.imageMessage.viewOnce = True
    other.Message.imageMessage.caption = "Private"
    assert not sources.live_message(other)


async def test_whatsapp_live_photo_historical_document_and_failures(tmp_path, monkeypatch):
    db = Store(tmp_path)
    history = wa.HistorySync()
    chat = history.Data.conversations.add()
    chat.ID = "synthetic@example.invalid"
    saved = chat.messages.add().message
    saved.key.ID = "prior"
    saved.messageTimestamp = 1800000000
    saved.pushName = "Alex"
    saved.message.documentMessage.fileName = "agenda.pdf"
    saved.message.documentMessage.fileLength = 42
    saved.message.documentMessage.mimetype = "application/pdf"
    live = incoming()
    image = live.Message.imageMessage
    image.mimetype = "image/jpeg"
    image.fileLength = 5
    image.caption = "Today"
    image.contextInfo.stanzaID = "prior"
    image.contextInfo.quotedMessage.documentMessage.fileName = "agenda.pdf"
    calls = []
    handlers = {}

    class Fake:
        def __init__(self, path):
            self.event = lambda kind: lambda fn: handlers.setdefault(kind, fn)
            self.event.qr = lambda fn: fn

        async def connect(self):
            for kind, data in [(ConnectedEv, None), (HistorySyncEv, history), (MessageEv, live)]:
                await handlers[kind](self, data)
            live.Info.ID = "second"
            await handlers[MessageEv](self, live)
            live.Info.ID = "big"
            image.fileLength = sources.MEDIA_LIMIT + 1
            await handlers[MessageEv](self, live)
            return asyncio.create_task(asyncio.Event().wait())

        async def download_any(self, payload):
            calls.append(payload)
            if len(calls) > 1:
                raise OSError("Private diagnostic")
            assert payload is live.Message
            return b"photo"

        async def disconnect(self):
            pass

    monkeypatch.setattr(wa_client, "NewAClient", Fake)
    await sources.read_whatsapp(tmp_path, db, seconds=0)
    assert len(calls) == 2

    def lookup(key):
        return db.get(mail.identifier("WhatsApp", chat.ID, key))

    assert "path" not in lookup("prior")["meta"]["media"]
    assert lookup("prior")["meta"]["speaker"] == "Alex"
    row = lookup("a")
    assert row["meta"]["quote"] == "[agenda.pdf]"
    assert tools_files.load(tmp_path, row["meta"]["media"]["path"], 10) == b"photo"
    assert "failed" in lookup("second")["meta"]["media"]["status"]
    assert "Private diagnostic" not in json.dumps(lookup("second"))
    assert "50 MiB" in lookup("big")["meta"]["media"]["status"]


def test_pairing_history_filtered_on_activation(tmp_path):
    db = Store(tmp_path)
    setup_auth.save(tmp_path / "setup.json", {"history": "90"})
    rows = [
        sources.record(
            "WhatsApp",
            "group",
            days,
            datetime.now(UTC) - timedelta(days=days),
            "Example",
            "Test",
            False,
        )
        for days in (1, 100)
    ]
    (tmp_path / setup_auth.HISTORY).write_text("".join(json.dumps(r) + "\n" for r in rows))
    setup_auth.load_history(tmp_path, db)
    assert db.get(rows[0]["id"]) and not db.get(rows[1]["id"])


def activate(db, source, linked, background):
    with db.db() as conn:
        conn.executemany(
            "INSERT INTO preferences VALUES (?,?)",
            [
                ("history.start." + source, linked.isoformat()),
                ("attention.start", background.isoformat()),
            ],
        )


@pytest.mark.parametrize(("choice", "size"), [("none", 3), ("all", 4)])
async def test_telegram_resume_only_wakes_once_after_both_grants(
    tmp_path, monkeypatch, choice, size
):
    db = Store(tmp_path)
    setup_auth.save(tmp_path / "setup.json", {"history": choice})
    start = datetime.now(UTC) - timedelta(days=4)
    activate(db, "telegram", start, start + timedelta(days=1))
    fake = Telegram([message(2, days=4), message(1, days=5)])
    monkeypatch.setattr(pair, "telegram", lambda: fake)
    await sources.read_telegram(db)
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()

    fake.history = [message(4, days=1, out=True), message(3, days=2), *fake.history]
    await sources.read_telegram(db)
    assert fake.calls[-1] == ("chat", None, 2)
    assert db.statuses()[0]["count"] == size
    # Simulate an interrupted history scan and a replay after the last watermark.
    with db.db() as conn:
        conn.execute("DELETE FROM preferences WHERE key GLOB 'telegram.history.*'")
    fake.history[0].message = "Older version of already stored row"
    await sources.read_telegram(db)
    assert db.get(mail.identifier("Telegram", 10, 4))["body"] == "Message"
    with db.db() as conn:
        jobs = list(conn.execute("SELECT record FROM attention"))
        assert sorted(row[0] for row in jobs) == sorted(
            mail.identifier("Telegram", 10, mid) for mid in (3, 4)
        )


@pytest.mark.parametrize("group", [True, False])
async def test_whatsapp_retains_conversation_title_and_skips_stale_live_events(
    tmp_path, monkeypatch, group
):
    db = Store(tmp_path)
    server = "g.us" if group else "example.invalid"
    title = "Workshop team" if group else "Alex"
    jid = "synthetic@" + server
    start = datetime.now(UTC) - timedelta(days=1)
    activate(db, "whatsapp", start, start)
    history = wa.HistorySync()
    chat = history.Data.conversations.add()
    chat.ID = jid
    chat.name = title
    earlier = chat.messages.add().message
    earlier.key.ID = "history"
    earlier.messageTimestamp = int(start.timestamp()) - 10
    earlier.message.conversation = "Question"
    handlers = {}

    class Fake:
        def __init__(self, path):
            self.event = lambda kind: lambda fn: handlers.setdefault(kind, fn)
            self.event.qr = lambda fn: fn

        async def connect(self):
            await handlers[ConnectedEv](self, None)
            await handlers[HistorySyncEv](self, history)
            for mid, mine, seconds in [("old", False, -5), ("new", False, 5), ("mine", True, 10)]:
                event = incoming()
                event.Info.ID = mid
                event.Info.MessageSource.Chat.Server = server
                event.Info.MessageSource.IsGroup = group
                event.Info.MessageSource.IsFromMe = mine
                event.Info.Timestamp = int(start.timestamp()) + seconds
                event.Info.Pushname = "Owner" if mine else "Alex"
                event.Message.conversation = "Answer"
                await handlers[MessageEv](self, event)
            return asyncio.create_task(asyncio.Event().wait())

        async def disconnect(self):
            pass

    monkeypatch.setattr(wa_client, "NewAClient", Fake)
    await sources.read_whatsapp(tmp_path, db, 0)
    for mid, speaker in [("new", "Alex"), ("mine", "me")]:
        row = db.get(mail.identifier("WhatsApp", jid, mid))
        assert row["title"] == title and row["meta"]["speaker"] == speaker
    with db.db() as conn:
        jobs = [r[0] for r in conn.execute("SELECT record FROM attention")]
        assert sorted(jobs) == sorted(
            mail.identifier("WhatsApp", jid, mid) for mid in ("new", "mine")
        )


@pytest.mark.parametrize("source", ["telegram", "whatsapp", "calendar"])
def test_watcher_retries_transient_failure_with_bound_but_stops_on_auth_error(
    tmp_path, monkeypatch, source
):
    db = Store(tmp_path)
    delays = []

    def retry(*args, **kwargs):
        if len(delays) < 8:
            raise ConnectionError("Private")
        raise PermissionError("Private")

    async def reconnect(*args, **kwargs):
        retry()

    def wait(delay):
        delays.append(delay)
        state = db.statuses()[0]["status"]
        assert "reconnecting" in state and "Private" not in state

    monkeypatch.setattr(sources, "read_telegram", reconnect)
    monkeypatch.setattr(sources, "read_whatsapp", reconnect)
    monkeypatch.setattr(sources, "refresh_calendar", retry)
    monkeypatch.setattr(sources, "sleep", wait)
    monkeypatch.setattr(sources.logging, "disable", lambda _: None)
    with pytest.raises(SystemExit) as stopped:
        sources.watch(tmp_path, source)
    assert stopped.value.code == 78
    assert delays == [1, 2, 4, 8, 16, 32, 60, 60]
    assert db.statuses()[0]["status"] == "Stopped · PermissionError"


@pytest.mark.parametrize("unlink", [False, True])
async def test_whatsapp_connection_event_distinguishes_sign_out(tmp_path, monkeypatch, unlink):
    from neonize.aioze.events import ConnectFailureEv, DisconnectedEv
    from neonize.proto.Neonize_pb2 import ConnectFailureReason

    callbacks = {}

    class Client:
        def __init__(self, path):
            self.event = lambda kind: lambda callback: callbacks.setdefault(kind, callback)
            self.event.qr = lambda callback: callback

        async def connect(self):
            await callbacks[ConnectedEv](self, None)
            if unlink:
                await callbacks[ConnectFailureEv](
                    self, ConnectFailureEv(Reason=ConnectFailureReason.LOGGED_OUT)
                )
            else:
                await callbacks[DisconnectedEv](self, None)
            return asyncio.create_task(asyncio.Event().wait())

        async def disconnect(self):
            pass

    monkeypatch.setattr(wa_client, "NewAClient", Client)
    with pytest.raises(PermissionError if unlink else ConnectionError):
        await sources.read_whatsapp(tmp_path, Store(tmp_path), 0)
