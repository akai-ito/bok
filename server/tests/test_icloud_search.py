"""Read-only search must retain mailbox priority regardless of response order."""

from contextlib import contextmanager
from threading import Barrier, Event

import pytest

from parallax import tools_mail as mail


@pytest.fixture
def folders(tmp_path, monkeypatch):
    path = tmp_path / "icloud.json"
    path.write_text('{"apple_id":"reader@example.org"}')
    path.chmod(0o600)
    searches = []
    sessions = []

    class Client:
        def list_folders(self):
            flags = {"Drafts": b"\\Drafts", "Sent": b"\\Sent"}
            return [
                ((flags.get(name, b""),), b"/", name)
                for name in ("Archive", "Drafts", "INBOX", "Sent", "Trips")
            ]

        def select_folder(self, name, readonly):
            assert readonly
            self.folder = name
            return {b"EXISTS": 15, b"UIDVALIDITY": 123}

        def search(self, criteria, charset=None):
            searches.append((self.folder, criteria))
            return [1, 2]

        def fetch(self, ids, fields):
            assert "BODY.PEEK[]<0.16384>" in fields
            result = {}
            for uid in ids:
                # A duplicate in every folder, and a unique message in each.
                name = "shared" if uid == 2 else self.folder
                raw = f"Message-ID: <{name}@example.org>\r\n\r\nReceipt".encode()
                result[uid] = {b"BODY[]<0>": raw, b"FLAGS": (), b"RFC822.SIZE": len(raw)}
            return result

    @contextmanager
    def session(*args):
        client = Client()
        sessions.append(client)
        try:
            yield client
        finally:
            client.closed = True

    monkeypatch.setattr(mail.imap, "session", session)
    return Client, searches, sessions


def test_concurrent_mailboxes_keep_sent_priority(tmp_path, folders, monkeypatch):
    client, searches, sessions = folders
    barrier = Barrier(3, timeout=3)
    select = client.select_folder

    def together(self, name, readonly):
        if not hasattr(self, "folder"):
            barrier.wait()
        return select(self, name, readonly)

    monkeypatch.setattr(client, "select_folder", together)
    rows = list(mail.scan(tmp_path, "icloud", "receipt", None, None, None, 30))
    assert [row["meta"]["folder"] for row in rows] == ["Sent", "Sent", "INBOX", "Archive", "Trips"]
    assert [row["meta"]["mailUID"] for row in rows] == [2, 1, 1, 1, 1]
    assert len(searches) == 4
    assert all(criteria == ["TEXT", "receipt", "UNDRAFT"] for _, criteria in searches)
    assert len(sessions) == 3 and all(s.closed for s in sessions)


def test_recent_and_targeted_search_are_distinct(tmp_path, folders):
    _, searches, sessions = folders
    rows = list(mail.scan(tmp_path, "icloud", "", None, None, None, 4, recent=True))
    assert sorted(searches) == [
        (folder, ["12:15", "UNDRAFT"]) for folder in ("Archive", "INBOX", "Sent", "Trips")
    ]
    assert [r["meta"]["folder"] for r in rows] == ["Sent", "Sent", "INBOX", "Archive", "Trips"]
    searches.clear()
    sessions.clear()
    rows = list(mail.scan(tmp_path, "icloud", "receipt", "Drafts", None, None, 4))
    assert len(sessions) == 1 and searches == [("Drafts", ["TEXT", "receipt"])]
    assert all(row["meta"]["isDraft"] for row in rows)


def test_cancelled_search_skips_preview_download(tmp_path, folders, monkeypatch):
    client, _, sessions = folders
    cancelled = Event()

    def cancel(*a, **kw):
        cancelled.set()
        return [1]

    monkeypatch.setattr(client, "search", cancel)
    monkeypatch.setattr(client, "fetch", lambda *a: pytest.fail("cancelled download"))
    assert not list(mail.scan(tmp_path, "icloud", "", None, None, None, 4, cancelled=cancelled))
    assert all(s.closed for s in sessions)


def test_failed_folder_is_not_an_empty_match(tmp_path, folders, monkeypatch):
    client, _, sessions = folders

    def search(self, *args, **kwargs):
        if self.folder == "Trips":
            raise mail.MailError("Search failed")
        return [1]

    monkeypatch.setattr(client, "search", search)
    with pytest.raises(mail.MailError, match="Search failed"):
        list(mail.scan(tmp_path, "icloud", "receipt", None, None, None, 4))
    assert all(s.closed for s in sessions)


def test_login_overlap_and_early_priority_hits(tmp_path, folders, monkeypatch):
    client, searches, _ = folders
    login = Barrier(3, timeout=3)
    open_archive = Event()
    select = client.select_folder
    previews = []

    def together(self):
        login.wait()

    def gated(self, name, readonly):
        if name in {"Archive", "Trips"}:
            assert open_archive.wait(3), "priority results must precede slower folders"
        return select(self, name, readonly)

    def publish(rows):
        previews.append(rows)
        open_archive.set()

    monkeypatch.setattr(client, "__init__", together)
    monkeypatch.setattr(client, "select_folder", gated)
    rows = list(mail.scan(tmp_path, "icloud", "receipt", None, None, None, 4, preview=publish))
    assert previews == [rows[:3]]
    assert len(rows) == 5
    assert sorted(folder for folder, _ in searches) == ["Archive", "INBOX", "Sent", "Trips"]


def test_failed_list_releases_waiting_helpers(tmp_path, folders, monkeypatch):
    client, _, sessions = folders

    def fail(self):
        raise mail.MailError("Listing failed")

    monkeypatch.setattr(client, "list_folders", fail)
    with pytest.raises(mail.MailError, match="Listing failed"):
        list(mail.scan(tmp_path, "icloud", "receipt", None, None, None, 4))
    assert all(s.closed for s in sessions)
