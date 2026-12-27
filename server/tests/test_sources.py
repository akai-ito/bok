from datetime import UTC, date, datetime
from zoneinfo import ZoneInfo

import pytest
from neonize.proto import Neonize_pb2 as wa

from parallax import mail, sources
from parallax.store import Store

ICAL = """BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Example//EN
BEGIN:VEVENT
UID:recurring
SUMMARY:Workshop
DTSTART:20300506T101500Z
DTEND:20300506T111500Z
RRULE:FREQ=WEEKLY;COUNT=5
EXDATE:20300513T101500Z
STATUS:TENTATIVE
END:VEVENT
END:VCALENDAR
"""


def test_later_events_and_exclusions():
    events = mail.events(ICAL, "cal", date(2030, 5, 1), date(2030, 7, 1), ZoneInfo("Europe/London"))
    assert len(events) == 4
    assert events[-1]["date"] == "2030-06-03T11:15:00+01:00"
    assert "Tentative" in events[-1]["body"]
    assert len({e["id"] for e in events}) == 4


def test_dav_credentials_stay_on_provider():
    assert mail.url(mail.BASE, "/123/").startswith(mail.BASE)
    for target in (
        "https://icloud.com.example.org/x",
        "http://icloud.com",
        "https://example.org@icloud.com",
        "//evil.example",
    ):
        with pytest.raises(ValueError):
            mail.url(mail.BASE, target)


def test_mail_peek_only(monkeypatch):
    class Box:
        def __init__(self, *args, **kwargs):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def login(self, *_):
            pass

        def select(self, folder, readonly):
            assert readonly
            return "OK", [b"5"]

        def response(self, _):
            return "OK", [b"9"]

        def fetch(self, span, fields):
            assert "BODY.PEEK[]" in fields
            return "OK", [
                (
                    b"1 (UID 82 BODY[]<0> {90}",
                    b"Subject: A meeting\r\nFrom: test@example.org\r\n\r\nMonday?",
                )
            ]

    monkeypatch.setattr(mail.imaplib, "IMAP4_SSL", Box)
    m = mail.inbox({"apple_id": "test", "app_password": "example-only"})[0]
    assert m["title"] == "A meeting"
    assert "Monday?" in m["body"]


def test_history_and_live_deduplicate(tmp_path):
    event = wa.HistorySync()
    chat = event.Data.conversations.add()
    chat.ID = "test@example.org"
    m = chat.messages.add().message
    m.message.conversation = "At the workshop"
    m.key.ID = "a"
    m.messageTimestamp = 1800000000
    row = next(sources.history_messages(event))
    live = wa.Message()
    live.Info.MessageSource.Chat.User = "test"
    live.Info.MessageSource.Chat.Server = "example.org"
    live.Info.ID = "a"
    live.Info.Timestamp = 1800000000000
    live.Message.extendedTextMessage.text = "Meet at the workshop"
    row2 = sources.live_message(live)
    assert row["date"] == row2["date"]
    db = Store(tmp_path)
    db.put([row, row2])
    assert len(db.search("workshop", "message", 20, 0)) == 1
    live.IsViewOnce = True
    assert sources.live_message(live) is None
    chat.ephemeralExpiration = 30
    assert list(sources.history_messages(event)) == []


def test_message_scope():
    args = (2, 3, datetime.now(UTC), "Test", "Hello", False)
    a = sources.record("Telegram", *args)
    b = sources.record("WhatsApp", *args)
    assert a["id"] != b["id"] and a["meta"]["restricted"]


def test_incomplete_calendar_response_is_rejected():
    from defusedxml import ElementTree

    for status, body in ((404, "Not found"), (200, "")):
        xml = f'<multistatus xmlns="DAV:"><response><propstat><status>HTTP/1.1 {status}</status><prop><calendar-data xmlns="urn:ietf:params:xml:ns:caldav">{body}</calendar-data></prop></propstat></response></multistatus>'
        with pytest.raises(ValueError):
            list(mail.checked_responses(ElementTree.fromstring(xml), mail.CAL + "calendar-data"))


def test_html_mail_never_executes_or_exposes_hidden_script():
    body = b"Content-Type: text/html\nFrom: workshop@example.org\n\n<div>Ready?</div><script>secret</script>"
    whole = mail.envelope(body, "t", datetime.now(UTC))
    assert whole["meta"]["complete"] and "Ready" in whole["body"] and "secret" not in whole["body"]
    assert not mail.envelope(body, "t", datetime.now(UTC), complete=False)["meta"]["complete"]
