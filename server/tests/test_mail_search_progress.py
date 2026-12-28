"""Mailbox response timing and malformed thread metadata must not hide mail."""

from datetime import UTC, datetime
from email import policy
from email.parser import BytesParser

import pytest

from parallax import mail, mail_drafts, tools_mail
from parallax.mailbox import MailError


@pytest.mark.parametrize("header", [b"<>", b"< >", b"<@example.org>", b"<invalid>"])
def test_invalid_message_id_preserves_distinct_mail_without_threading(header):
    raw = b"From: Sender <reader@example.org>\r\nMessage-ID: " + header + b"\r\n\r\nHello"
    seen = set()
    for uid in (1, 2):
        row = mail.envelope(raw, uid, datetime.now(UTC))
        assert row["meta"]["messageID"] is None
        assert row["body"].endswith("Hello")
        assert tools_mail.unique(row, seen)
    letter = BytesParser(policy=policy.default).parsebytes(raw)
    with pytest.raises(MailError, match="valid Message-ID"):
        mail_drafts.compose({}, letter, {}, False, [])


@pytest.mark.parametrize("complete", [False, True])
def test_broken_related_part_keeps_readable_siblings(complete):
    raw = (
        b"From: Sender <reader@example.org>\r\n"
        b"Content-Type: multipart/alternative; boundary=outer\r\n\r\n"
        b"--outer\r\nContent-Type: text/plain\r\n\r\nAn intact preview\r\n"
        b"--outer\r\nContent-Type: multipart/related; boundary=inner\r\n\r\n"
        b"unparsed data"
    )
    if complete:
        raw += (
            b"\r\n--outer\r\nContent-Type: text/html\r\n\r\n"
            b"<p>Readable HTML</p>\r\n--outer--\r\n"
        )
    row = mail.envelope(raw, 7, datetime.now(UTC), complete=complete, reading=True)
    assert row["body"].endswith("An intact preview")
    assert row["meta"]["hasHTML"] is complete
    assert row["meta"]["truncated"]
    assert not row["meta"]["complete"]
    if complete:
        assert "Readable HTML" in str(row["meta"]["mailBlocks"])


async def test_mail_preview_is_replaced_with_fully_ranked_live_hits(tmp_path, monkeypatch):
    from threading import Event

    from parallax import tools
    from parallax.store import Store

    db = Store(tmp_path)
    received = Event()

    def row(key, day):
        return {
            "id": key,
            "kind": "mail",
            "title": "Receipt",
            "date": "2030-05-0" + day,
            "source": "Gmail",
            "body": "",
            "meta": {"provider": "gmail"},
        }

    first = row("sent", "2")
    rest = row("archive", "3")

    def scan(*args, preview, **kwargs):
        preview([first])
        assert received.wait(3)
        return [first, rest]

    monkeypatch.setattr(tools.mailbox, "configured", lambda home: ["gmail"])
    monkeypatch.setattr(tools_mail, "scan", scan)
    batches = tools.search_pages(tmp_path, db, "Receipt", "mail", 2, 0)
    assert await anext(batches) == {"items": [first], "pending": ["gmail"], "errors": []}
    assert tools.lookup(db, first["id"])["id"] == first["id"]
    received.set()
    assert await anext(batches) == {"items": [rest, first], "pending": [], "errors": []}
    with pytest.raises(StopAsyncIteration):
        await anext(batches)


async def test_abandoning_a_mail_preview_cancels_its_scan(tmp_path, monkeypatch):
    import asyncio
    from threading import Event

    from parallax import tools
    from parallax.store import Store

    stopped = Event()

    def scan(*args, preview, cancelled, **kwargs):
        preview([])
        if cancelled.wait(3):
            stopped.set()
        return []

    monkeypatch.setattr(tools.mailbox, "configured", lambda home: ["gmail"])
    monkeypatch.setattr(tools_mail, "scan", scan)
    batches = tools.search_pages(tmp_path, Store(tmp_path), "Receipt", "mail", 2, 0)
    assert (await anext(batches))["pending"] == ["gmail"]
    await batches.aclose()
    assert await asyncio.to_thread(stopped.wait, 3)
