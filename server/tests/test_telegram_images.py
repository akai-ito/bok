"""Synthetic Telegram image history. No network or live sessions."""

import asyncio
from datetime import UTC, datetime, timedelta
from types import SimpleNamespace

import pytest
from telethon import errors, types

from parallax import mail, pair, setup_auth, setup_workers, sources, tools_files
from parallax.store import Store

PEER = 10
OTHER = 11
IMAGE = b"synthetic photo"


def message(mid, *, peer=PEER, days=6, document=False, size=None):
    media = types.MessageMediaDocument() if document else types.MessageMediaPhoto()
    return SimpleNamespace(
        id=mid,
        date=datetime.now(UTC) - timedelta(days=days),
        chat_id=peer,
        out=False,
        sender=types.User(id=1, first_name="Example"),
        message="Caption",
        media=media,
        file=SimpleNamespace(
            name="photo.jpg", mime_type="image/jpeg", size=len(IMAGE) if size is None else size
        ),
        ttl_period=None,
        sticker=None,
        reply_to_msg_id=None,
    )


def key(mid, peer=PEER):
    return mail.identifier("Telegram", peer, mid)


class Telegram:
    def __init__(self, messages):
        self.messages = messages
        self.scans = []
        self.downloaded = []
        self.done = asyncio.Event()
        self.handlers = {}
        self.hook = None

    def add_event_handler(self, callback, event):
        self.handlers[type(event)] = callback

    async def connect(self):
        pass

    async def disconnect(self):
        pass

    async def is_user_authorized(self):
        return True

    async def run_until_disconnected(self):
        await asyncio.wait_for(self.done.wait(), 2)

    async def iter_dialogs(self, **kwargs):
        yield SimpleNamespace(id=PEER, entity="chat", name="Example", is_user=True)

    async def iter_messages(self, entity, **options):
        self.scans.append((entity, options))
        if entity == "chat":
            return
        assert entity == PEER and options["wait_time"] >= 1
        photos = isinstance(options["filter"], types.InputMessagesFilterPhotos)
        for msg in self.messages:
            if photos == isinstance(msg.media, types.MessageMediaPhoto):

                async def download_media(file, progress_callback, msg=msg):
                    assert file is bytes
                    self.downloaded.append(msg.id)
                    if self.hook:
                        self.hook()
                    progress_callback(len(IMAGE), len(IMAGE))
                    return IMAGE

                msg.download_media = download_media
                yield msg


@pytest.fixture()
def history(tmp_path, monkeypatch):
    db = Store(tmp_path)
    setup_auth.save(tmp_path / "setup.json", {"complete": True, "history": "90"})
    setup_workers.queue_changes(db, True)
    linked = datetime.now(UTC)
    with db.db() as conn:
        conn.execute(
            "INSERT INTO preferences VALUES('history.start.telegram',?)", (linked.isoformat(),)
        )
    waits = []

    async def pause(seconds):
        waits.append(seconds)

    monkeypatch.setattr(sources.asyncio, "sleep", pause)
    return db, linked, waits


def seed(db, *messages):
    db.put(
        [sources.telegram_row(msg, msg.chat_id, "Example") for msg in messages], insert_only=True
    )


async def recover(history, fake):
    db, linked, _ = history
    peers = {mail.identifier("Telegram", PEER): PEER}
    await sources.telegram_images(db, fake, peers, linked, "90")


async def test_image_recovery_is_scoped_and_not_repeated(history):
    db, _, _ = history
    photo, doc, edited, expired, gone = [message(i, document=i == 2) for i in range(1, 6)]
    old, large = message(6, days=120), message(7, size=sources.MEDIA_LIMIT + 1)
    other = message(8, peer=OTHER)
    seed(db, photo, doc, edited, expired, gone, old, large, other)
    edited.message = "New caption"
    expired.media.ttl_seconds = 30
    fake = Telegram([message(9), large, expired, edited, doc, photo, old])
    await recover(history, fake)
    assert fake.downloaded == [1, 2]
    for n in [1, 2]:
        media = db.get(key(n))["meta"]["media"]
        assert media["sha256"]
        assert tools_files.load(db.path.parent, media["path"], 100) == IMAGE
    assert not db.get(key(9))
    for n in (3, 4, 5):
        assert db.get(key(n))["meta"]["media"]["status"] == "Photo unavailable"
    for n in (6, 7):
        assert db.get(key(n))["meta"]["media"]["status"] == sources.HISTORICAL_MEDIA
    assert db.get(key(8, OTHER))["meta"]["media"]["status"] == sources.HISTORICAL_MEDIA
    await recover(history, fake)
    assert len(fake.scans) == 2
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()


@pytest.mark.parametrize("operation", ["delete", "edit", "disconnect", "scope"])
async def test_download_discards_stale_file(history, operation):
    db, _, _ = history
    photo = message(1)
    seed(db, photo)
    fake = Telegram([photo])

    def change():
        if operation == "delete":
            with db.db() as conn:
                conn.execute("DELETE FROM records")
        if operation == "edit":
            with db.db() as conn:
                conn.execute("UPDATE records SET body='Changed',meta=json_remove(meta,'$.media')")
        if operation == "disconnect":
            setup_workers.forget_cache(db, "telegram", {})
        if operation == "scope":
            setup_auth.save(db.path.parent / "setup.json", {"complete": True, "history": "none"})

    fake.hook = change
    await recover(history, fake)
    assert fake.downloaded == [1]
    assert not list((db.path.parent / "workspace").rglob("*.jpg"))
    row = db.get(key(1))
    assert not row or not row["meta"].get("media", {}).get("path")


async def test_flood_pause_then_resume_and_owner_boundary(history):
    db, _, waits = history
    photo = message(1)
    seed(db, photo)
    fake = Telegram([photo])

    def fail_once():
        fake.hook = None
        raise errors.FloodWaitError(request=None, capture=17)

    fake.hook = fail_once
    await recover(history, fake)
    assert 18 in waits and fake.downloaded == [1, 1]
    assert db.get(key(1))["meta"]["media"].get("path")
    seed(db, message(2))
    with db.db() as conn:
        conn.execute("DELETE FROM preferences WHERE key='history.start.telegram'")
    await recover(history, fake)
    assert len(fake.scans) == 2


async def test_watcher_uses_existing_session_and_import_cursor(history, monkeypatch):
    db, _, _ = history
    photo = message(1)
    seed(db, photo)
    cursor = "telegram.history." + mail.identifier(PEER)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES(?,?)", (cursor, '["90", 200]'))
    fake = Telegram([photo])
    monkeypatch.setattr(pair, "telegram", lambda: fake)

    async def wait(*args):
        await asyncio.Event().wait()

    original = sources.telegram_images

    async def finish_pass(*args):
        await original(*args)
        fake.done.set()

    monkeypatch.setattr(sources, "telegram_images", finish_pass)
    monkeypatch.setattr(sources.chat_images, "refresh", wait)
    with pytest.raises(ConnectionError, match="Telegram disconnected"):
        await sources.read_telegram(db, watch=True)
    assert fake.scans[0] == ("chat", {"limit": None, "min_id": 200})
    assert fake.downloaded == [1]
    assert db.get(key(1))["meta"]["media"].get("path")
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()


async def test_cancelled_export_is_removed(history, monkeypatch):
    db, _, _ = history
    photo = message(1)
    seed(db, photo)
    loop = asyncio.get_running_loop()
    export = tools_files.export

    def cancel_after_write(*args):
        saved = export(*args)
        loop.call_soon_threadsafe(task.cancel)
        return saved

    monkeypatch.setattr(tools_files, "export", cancel_after_write)
    task = asyncio.create_task(recover(history, Telegram([photo])))
    with pytest.raises(asyncio.CancelledError):
        await task
    assert not list((db.path.parent / "workspace").rglob("*.jpg"))
    assert db.get(key(1))["meta"]["media"]["status"] == sources.HISTORICAL_MEDIA


async def test_disabled_history_and_no_link_do_not_query_provider(history):
    db, linked, _ = history
    photo = message(1)
    seed(db, photo)
    fake = Telegram([photo])
    peers = {mail.identifier("Telegram", PEER): PEER}
    await sources.telegram_images(db, fake, peers, None, "90")
    setup_auth.save(db.path.parent / "setup.json", {"complete": True, "history": "none"})
    await sources.telegram_images(db, fake, peers, linked, "none")
    assert not fake.scans and not fake.downloaded
