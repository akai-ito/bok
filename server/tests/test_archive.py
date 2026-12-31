"""No network, real accounts or device sessions. Synthetic connector and store exercises."""

import hashlib
import io
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from email.message import EmailMessage
from types import SimpleNamespace
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from neonize.proto import Neonize_pb2 as wa
from PIL import Image
from telethon import types

from parallax import (
    api,
    archive,
    mail,
    mailbox,
    setup_workers,
    sources,
    tools,
    tools_files,
    uploads,
)
from parallax.database import files, saved, settings
from parallax.store import Store, stamp

URL = "/v1/files/archive"
TOKEN = "z" * 40


@pytest.fixture
def db(tmp_path):
    settings.save(tmp_path, {"complete": True})
    (tmp_path / "telegram.session").touch()
    return Store(tmp_path)


def cached(db, number, *, when=None, data=b"Example"):
    row = sources.record("Telegram", 42, number, when or datetime.now(UTC), "Room", "File", False)
    media = tools_files.export(db.path.parent, data, "paper.txt", "text/plain")
    media["sha256"] = hashlib.sha256(data).hexdigest()
    row["meta"]["media"] = media
    db.put([row])
    return row


def test_policy_default_new_all_with_disk_pause_and_duplicate_files(db, monkeypatch):
    home = db.path.parent
    old = cached(db, 1, when=datetime.now(UTC) - timedelta(days=1))
    app = api.make_app(home, TOKEN)
    with TestClient(app, headers={"Authorization": "Bearer " + TOKEN}) as c:
        assert c.get(URL, headers={"Authorization": "invalid"}).status_code == 401
        assert c.get(URL).json() == [
            {
                "provider": "telegram",
                "mode": "on_demand",
                "pending": 0,
                "gaps": 0,
                "files": 0,
                "bytes": 0,
                "total_bytes": 0,
                "paused": False,
                "scanning": False,
            }
        ]
        assert c.put(URL + "/gmail", json={"mode": "all"}).status_code == 404
        assert c.put(URL + "/telegram", json={"mode": "invalid"}).status_code == 422
        assert c.put(URL + "/telegram", json={"mode": "new"}).json()["pending"] == 0
        new = cached(db, 2)
        assert c.put(URL + "/telegram", json={"mode": "new"}).json()["pending"] == 1
        monkeypatch.setattr(archive, "low_space", lambda _: True)
        archive.process(db)
        assert c.get(URL).json()[0]["paused"]
        assert not (home / "files").exists()
        monkeypatch.setattr(archive, "low_space", lambda _: False)
        archive.process(db)
        assert c.get("/v1/files/attachments/" + old["id"]).json() == []
        [item] = c.get("/v1/files/attachments/" + new["id"]).json()
        assert c.get("/v1/files/" + item["id"]).content == b"Example"
        assert c.put(URL + "/telegram", json={"mode": "all"}).json()["pending"] == 1
        archive.process(db)
        status = c.get(URL).json()[0]
        assert status["files"] == 2 and status["bytes"] == 7 and not status["pending"]
        assert status["total_bytes"] == 7
        assert len(list((home / "files").iterdir())) == 1
        c.put(URL + "/telegram", json={"mode": "on_demand"})
        cached(db, 3, data=b"Different")
        archive.process(db)
        assert c.get(URL).json()[0]["files"] == 2
        assert c.get("/v1/files/" + item["id"]).content == b"Example"


def test_saved_cached_file_survives_disconnect(db):
    row = cached(db, 3)
    home = db.path.parent
    db.put(
        [
            {
                "id": "saved",
                "kind": "saved",
                "body": "Note",
                "title": "Saved",
                "date": stamp(),
                "source": "Telegram",
                "meta": {"origin": row["id"]},
            }
        ]
    )
    setup_workers.forget_cache(db, "telegram", {})
    tools_files.collect(db)
    with db.db() as conn:
        [item] = files.linked(conn, "saved")
        assert not files.linked(conn, row["id"])
        digest = files.find(conn, item["id"])["sha256"]
    assert tools_files.object_path(home, digest).read_bytes() == b"Example"
    db.delete("saved")
    tools_files.collect(db)
    assert not tools_files.object_path(home, digest).exists()


def test_saved_upload_survives_thread_removal_and_shared_content(db):
    from contextlib import ExitStack

    home = db.path.parent
    turns = []
    for name in ("a.txt", "b.txt"):
        key = str(uuid4())
        turns.append(key)
        db.chats.begin(key, key, "Question")
        with ExitStack() as cleanup:
            items = uploads.save(db, [(name, b"The same text")], cleanup)
            db.chats.finish(key, "Answer", {"uploads": items})
            cleanup.pop_all()
    with db.db() as conn:
        saved_id = saved.save(conn, turn_id=turns[0], quote_id=None, when=stamp())["id"]
    for key in turns:
        uploads.remove_thread(home, db, key)
        db.chats.edit(key, delete=True)
        tools_files.collect(db)
    with db.db() as conn:
        [item] = files.linked(conn, saved_id)
        assert item["name"] == "a.txt"
        assert files.find(conn, items[0]["id"]) is None
    [path] = list((home / "files").iterdir())
    assert path.read_bytes() == b"The same text"
    db.delete(saved_id)
    tools_files.collect(db)
    assert not path.exists()


def test_missing_or_changed_cache_is_reported(db):
    row = cached(db, 1)
    (db.path.parent / "workspace" / row["meta"]["media"]["path"]).write_text("Changed")
    with db.db() as conn:
        files.configure(conn, "telegram", "all")
    archive.process(db)
    with db.db() as conn:
        assert files.report(conn, "telegram")["gaps"] == 1
        assert not files.linked(conn, row["id"])


def test_mail_backfill_is_opt_in_skips_pixels_and_inline_images(db, monkeypatch):
    monkeypatch.setattr(archive.setup, "ready", lambda home: ["gmail"])
    monkeypatch.setattr(
        mailbox,
        "account",
        lambda home, provider: {"provider": "gmail", "key": "test", "folders": {"sent": "Sent"}},
    )
    attempts = []

    @contextmanager
    def session(*args):
        attempts.append("session")
        yield object()

    monkeypatch.setattr(mailbox, "session", session)
    letter = EmailMessage()
    letter.set_content("Hello")
    letter.add_attachment(b"paper", maintype="text", subtype="plain", filename="paper.txt")
    for w, disposition in ((1, "attachment"), (24, "inline")):
        pixel = io.BytesIO()
        Image.new("RGB", (w, w)).save(pixel, "PNG")
        letter.add_attachment(
            pixel.getvalue(),
            maintype="image",
            subtype="png",
            filename="logo.png",
            disposition=disposition,
        )
    monkeypatch.setattr(archive.mail_drafts, "original", lambda *args: letter)
    db.put(
        [
            {
                "id": "test",
                "kind": "mail",
                "source": "Gmail Inbox",
                "title": "Paper",
                "date": stamp(),
                "body": "",
                "meta": {"provider": "gmail", "account": "test", "truncated": True},
            }
        ]
    )
    archive.process(db)
    assert not attempts
    with db.db() as conn:
        files.configure(conn, "gmail", "all")
        for folder in ("INBOX", "Sent"):
            conn.execute(
                "INSERT INTO archive_mail_history VALUES(?,?,?,?,?)",
                ("gmail", folder, "test", 1, 0),
            )
    archive.process(db)
    with db.db() as conn:
        [item] = files.linked(conn, "test")
        assert item["bytes"] == 5 and item["name"] == "paper.txt"
    app = api.make_app(db.path.parent, TOKEN)
    telegram = cached(db, 5, data=b"paper")
    with TestClient(app, headers={"Authorization": "Bearer " + TOKEN}) as c:
        assert c.post("/v1/mail/test/files/2", json={}).json()["text"] == "paper"
        assert c.put(URL + "/telegram", json={"mode": "all"}).json()["total_bytes"] == 5
        archive.archive_row(db, "telegram", telegram["id"])
        [status] = c.get(URL).json()
        assert status["bytes"] == status["total_bytes"] == 5
    assert tools.open_item(db.path.parent, db, "test", part=2)["text"] == "paper"
    assert attempts == ["session"]


@pytest.mark.parametrize("field", ["audioMessage", "videoMessage"])
def test_whatsapp_audio_and_video_omit_expiring_and_view_once(field):
    message = wa.Message().Message
    data = getattr(message, field)
    data.mimetype = "audio/ogg" if field == "audioMessage" else "video/mp4"
    data.fileLength = 213
    assert sources.wa_details(message)[1]["media"]["bytes"] == 213
    data.contextInfo.expiration = 10
    assert not sources.wa_details(message)
    data.contextInfo.expiration = 0
    data.viewOnce = True
    assert not sources.wa_details(message)


async def test_telegram_history_verifies_identity_and_grant_after_download(db, monkeypatch):
    async def no_delay(_):
        pass

    monkeypatch.setattr(archive.asyncio, "sleep", no_delay)
    peer = 35
    now = datetime.now(UTC).replace(microsecond=0)

    async def download(*, file, progress_callback):
        assert file is bytes
        progress_callback(5, 5)
        with db.db() as conn:
            files.configure(conn, "telegram", "on_demand")
        return b"bytes"

    msg = SimpleNamespace(
        id=1,
        chat_id=peer,
        date=now,
        out=False,
        message="",
        media=types.MessageMediaDocument(),
        file=SimpleNamespace(name="clip.mp4", mime_type="video/mp4", size=5),
        ttl_period=None,
        sticker=None,
        reply_to_msg_id=None,
        sender=types.User(id=1),
        download_media=download,
    )
    row = sources.telegram_row(msg, peer, "Example")
    db.put([row])

    async def history(*args, **kwargs):
        yield msg

    client = SimpleNamespace(iter_messages=history)
    dialogs = {mail.identifier("Telegram", peer): peer}
    with db.db() as conn:
        files.configure(conn, "telegram", "all")
    await archive.telegram_pass(db, client, dialogs)
    with db.db() as conn:
        assert files.mode(conn, "telegram") == "on_demand"
        assert not files.linked(conn, row["id"])
        files.configure(conn, "telegram", "all")
    msg.ttl_period = 5
    await archive.telegram_pass(db, client, dialogs)
    with db.db() as conn:
        assert files.report(conn, "telegram")["gaps"] == 1
        assert not files.linked(conn, row["id"])


def test_older_imap_pages_do_not_advance_live_mail_or_trigger_reviews(db, monkeypatch):
    from parallax import setup_auth
    from parallax.database import attachments

    home = db.path.parent
    cfg = {
        "address": "reader@example.invalid",
        "folders": {"sent": "Sent", "drafts": "Drafts", "archive": "Archive", "trash": "Trash"},
    }
    setup_auth.save(home / "gmail.json", cfg)
    account = mailbox.account(home, "gmail")
    letter = EmailMessage()
    letter["Subject"] = "Meeting"
    letter.set_content("Details")
    letter.add_attachment(b"paper", maintype="application", subtype="pdf", filename="example.pdf")
    raw = letter.as_bytes()

    class Server:
        validity = 8

        def select_folder(self, folder, readonly):
            assert readonly
            return {b"UIDVALIDITY": self.validity, b"UIDNEXT": 76}

        def search(self, criteria):
            return list(range(1, 76))

        def fetch(self, ids, fields):
            assert len(ids) <= 20 and all(
                "BODY" not in field or "PEEK" in field for field in fields
            )
            return {
                uid: {
                    b"BODY[]<0>": raw,
                    b"RFC822.SIZE": len(raw),
                    b"FLAGS": (),
                    b"INTERNALDATE": datetime.now(UTC),
                }
                for uid in ids
            }

    server = Server()
    app = api.make_app(home, TOKEN)
    with TestClient(app, headers={"Authorization": "Bearer " + TOKEN}) as client:
        assert client.put(URL + "/gmail", json={"mode": "all"}).json()["scanning"]
        for _ in range(4):
            archive.older_mail(db, server, account, "INBOX")
        with db.db() as conn:
            assert attachments.cursor(conn, "gmail", "INBOX")["next_uid"] == 0
            assert conn.execute("SELECT count(*) FROM mail").fetchone()[0] == 75
            assert not conn.execute("SELECT 1 FROM mailbox_sync").fetchone()
            assert not conn.execute("SELECT 1 FROM attention").fetchone()
        archive.older_mail(db, server, account, "Sent")
        server.validity += 1
        archive.older_mail(db, server, account, "Sent")
        status = next(item for item in client.get(URL).json() if item["provider"] == "gmail")
        assert not status["scanning"] and status["gaps"] == 1
        setup_workers.forget_cache(db, "gmail", account)
        with db.db() as conn:
            assert not attachments.cursor(conn, "gmail", "INBOX")
            assert files.mode(conn, "gmail") == "on_demand"
