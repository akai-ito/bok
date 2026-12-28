import asyncio
import sqlite3
import threading
from contextlib import closing
from datetime import UTC, datetime
from types import SimpleNamespace

import pytest
from neonize.proto import Neonize_pb2 as wa

from parallax import setup_auth, setup_workers, sources
from parallax import whatsapp_history as history
from parallax.store import Store

JID = "club@g.us"
TS = 1800000000


def seed(home, choice="all"):
    setup_auth.save(home / "setup.json", {"complete": True, "history": choice})
    with closing(sqlite3.connect(home / "whatsapp.db")) as conn:
        conn.executescript("""
            CREATE TABLE whatsmeow_device(jid,lid);
            CREATE TABLE whatsmeow_contacts(their_jid,full_name,push_name,business_name);
            CREATE TABLE whatsmeow_lid_map(lid,pn);
            CREATE TABLE whatsmeow_message_secrets(chat_jid,message_id,sender_jid);
            INSERT INTO whatsmeow_message_secrets VALUES('club@g.us','current','member@lid');
            INSERT INTO whatsmeow_message_secrets VALUES('club@g.us','older','member@lid');
        """)
    db = Store(home)
    setup_workers.queue_changes(db, True)
    db.put(
        [
            sources.record(
                "WhatsApp", JID, "current", datetime.fromtimestamp(TS, UTC), "Club", "Now", True
            )
        ]
    )
    return db


def packet(mid, timestamp, *, end=False, chat_id=JID):
    ev = wa.HistorySync()
    ev.Data.syncType = ev.Data.ON_DEMAND
    chat = ev.Data.conversations.add()
    chat.ID = chat_id
    chat.name = "Club"
    if end:
        chat.endOfHistoryTransferType = chat.COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY
    m = chat.messages.add().message
    m.key.ID = mid
    m.messageTimestamp = timestamp
    m.message.conversation = "Earlier"
    return ev


async def test_known_anchors_and_paging_without_repeating_finished_chat(tmp_path, monkeypatch):
    db = seed(tmp_path)
    db.put(
        [
            sources.record(
                "WhatsApp", "orphan@lid", "absent", datetime.now(UTC), "Book", "Lost anchor", False
            )
        ]
    )
    loop = asyncio.get_running_loop()
    requests = []

    async def no_pause(_):
        pass

    monkeypatch.setattr(history.asyncio, "sleep", no_pause)

    def request(chat, mid, mine, timestamp, count):
        requests.append((chat.User, chat.Server, mid, mine, timestamp, count))
        loop.call_soon_threadsafe(job.received, packet("other", TS - 3, chat_id="other@g.us").Data)
        response = (
            packet("older", TS - 20) if mid == "current" else packet("first", TS - 30, end=True)
        )
        loop.call_soon_threadsafe(job.received, response.Data)

    job = history.History(tmp_path, db, SimpleNamespace(request_history_sync=request))
    await asyncio.wait_for(job.recover("all"), timeout=2)
    assert requests == [
        ("club", "g.us", "current", True, TS, 1000),
        ("club", "g.us", "older", False, TS - 20, 1000),
    ]
    assert "1/2 chats" in db.statuses()[0]["status"]
    await job.recover("all")
    assert len(requests) == 2


@pytest.mark.parametrize("restricted", [True, False])
async def test_refusal_and_repeated_page_stop_without_marking_complete(tmp_path, restricted):
    db = seed(tmp_path)
    job = history.History(tmp_path, db, None)

    async def previous(_):
        data = packet("earlier", TS - 10 if restricted else TS).Data.conversations[0]
        if restricted:
            data.endOfHistoryTransferType = (
                data.COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS
            )
        return data

    job.previous = previous
    await job.recover("all")
    assert "1 limited" in db.statuses()[0]["status"]


async def test_bounded_history_and_no_grant(tmp_path):
    db = seed(tmp_path, "none")
    job = history.History(tmp_path, db, None)

    async def previous(_):
        pytest.fail("Owner chose new activity only")

    job.previous = previous
    await job.recover("all")
    await job.recover("none")


async def test_historical_attachment_recovered_once_and_never_overwrites_edit(tmp_path):
    db = seed(tmp_path)
    event = packet("older", TS - 5)
    block = event.Data.conversations[0].messages[0].message.message
    block.imageMessage.fileLength = 5
    block.imageMessage.mimetype = "image/jpeg"
    entries = list(sources.history_entries(event))
    row = entries[0][0]
    db.put([row])
    calls = []

    def download(message):
        calls.append(message)
        return b"photo"

    job = history.History(tmp_path, db, SimpleNamespace(download_any=download))
    anchors, total = history.anchors(db)
    assert total == 1 and anchors[0].mid == "current"
    await job.restore_files(entries)
    await job.restore_files(entries)
    assert len(calls) == 1 and db.get(row["id"])["meta"]["media"]["path"]
    assert history.anchors(db)[0][0].mid == "older"
    db.put([dict(row, body="Edited", meta={})])
    await job.restore_files(entries)
    assert len(calls) == 1
    assert db.get(row["id"])["body"] == "Edited"
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 0


async def test_real_watcher_bridge_uses_one_existing_session(tmp_path, monkeypatch):
    db = seed(tmp_path)
    callbacks = {}
    stopped = threading.Event()

    class Events:
        def __call__(self, kind):
            return lambda callback: callbacks.setdefault(kind, callback)

        def qr(self, callback):
            callbacks["qr"] = callback

    class Fake:
        event = Events()

        def __init__(self, session):
            assert session == str(tmp_path / "whatsapp.db")

        def connect(self):
            callbacks[wa.Connected](self, None)
            stopped.wait(4)

        def request_history_sync(self, *args):
            ev = packet("older", TS - 50, end=True)
            callbacks[wa.HistorySync](self, ev)
            callbacks[wa.HistorySync](self, ev)

        def stop(self):
            stopped.set()

    async def run(self):
        await self.recover("all")
        callbacks[wa.Disconnected](self.client, None)

    monkeypatch.setattr(history, "NewClient", Fake)
    monkeypatch.setattr(history.History, "run", run)
    with pytest.raises(ConnectionError, match="disconnected"):
        await asyncio.wait_for(sources.read_whatsapp(tmp_path, db, None), timeout=3)
    assert stopped.is_set()
    assert len(db.search("", "message", 10, 0)) == 2
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 0


async def test_older_cursor_survives_missing_provider_index_and_new_activity(tmp_path):
    db = seed(tmp_path)
    event = packet("before", TS - 10)
    entries = list(sources.history_entries(event))
    db.put([r for r, _ in entries], insert_only=True)
    history.imported(db, event.Data, entries)
    history.remember(db, [history.Anchor(JID, "after", False, TS + 10)])
    with closing(sqlite3.connect(tmp_path / "whatsapp.db")) as conn, conn:
        conn.execute("delete from whatsmeow_message_secrets")
    assert history.anchors(db)[0][0].mid == "before"
    setup_workers.forget_cache(db, "whatsapp", {})
    with db.db() as conn:
        assert not conn.execute(
            "SELECT 1 FROM preferences WHERE key GLOB 'whatsapp.cursor.*'"
        ).fetchone()


async def test_transient_timeout_and_same_second_page(tmp_path, monkeypatch):
    db = seed(tmp_path)
    job = history.History(tmp_path, db, None)
    seen = []

    async def previous(anchor):
        seen.append(anchor.mid)
        if len(seen) == 1:
            raise TimeoutError
        return packet("earlier", TS, end=anchor.mid == "earlier").Data.conversations[0]

    async def no_pause(_):
        pass

    monkeypatch.setattr(history.asyncio, "sleep", no_pause)
    job.previous = previous
    await job.recover("all")
    assert seen == ["current", "current", "earlier"]


def test_existing_file_can_match_across_chats(tmp_path):
    from parallax import tools, tools_files

    db = seed(tmp_path)
    rows = []
    for i, jid in enumerate(["one@g.us", "two@g.us"]):
        r = sources.record(
            "WhatsApp", jid, str(i), datetime.now(UTC), "Club", "[Attachment]", False
        )
        r["meta"]["media"] = tools_files.export(tmp_path, b"example", "a.txt", "text/plain")
        rows.append(r)
    db.put(rows)
    sources.fingerprint_downloads(db)
    matches = tools.media_matches(db, db.get(rows[0]["id"]))
    assert matches["items"][0]["match"] == "Same file"
