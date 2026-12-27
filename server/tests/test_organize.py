from datetime import UTC, datetime

import httpx
import pytest

from parallax import organize, sources
from parallax.attention import Proposal
from parallax.store import Store


def test_calendar_only_changes_untouched_events_in_the_same_conversation(tmp_path):
    db = Store(tmp_path)
    messages = sources.record("Telegram", "a", 1, datetime.now(UTC), "Club", "Confirmed at 7", True)
    other = sources.record("Telegram", "b", 2, datetime.now(UTC), "Club", "Cancelled", False)
    cfg = {"calendar_url": "https://caldav.icloud.com/example/"}
    files = {}
    etag = "v1"

    def respond(req):
        key = req.url.path
        if req.method == "GET":
            return httpx.Response(200, content=files[key], headers={"ETag": etag})
        if key in files:
            assert req.headers["if-match"] == etag
        else:
            assert req.headers["if-none-match"] == "*"
        if req.method == "PUT":
            files[key] = req.content
            assert b"ATTENDEE" not in req.content
        elif req.method == "DELETE":
            del files[key]
        return httpx.Response(204)

    draft = Proposal(
        action="create",
        title="Workshop",
        description="Workshop confirmed",
        evidence="Confirmed at 7",
        confirmed=True,
        start="2031-02-02T19:00:00+01:00",
        end="2031-02-02T20:00:00+01:00",
    )
    with httpx.Client(transport=httpx.MockTransport(respond)) as c:
        run = lambda row: organize.calendar(c, cfg, db, row, draft)
        assert run(messages) == "applied"
        assert run(messages) == "review"
        draft.previous_start = draft.start
        draft.start = "2031-02-02T19:30:00+01:00"
        draft.action = "reschedule"
        assert run(other) == "review"
        assert run(messages) == "applied"
        draft.previous_start = draft.start
        draft.action = "cancel"
        etag = "changed"
        assert run(messages) == "review"
        etag = "v1"
        assert run(messages) == "applied"
        assert len(files) == 1
        assert b"Cancelled" in next(iter(files.values()))
        assert b"TRANSP:TRANSPARENT" in next(iter(files.values()))


@pytest.mark.parametrize("value", ["1985-02-03", "--02-31", "--02-03\nADR:bad"])
def test_contact_no_invented_year_or_bad_dates(value):
    p = Proposal(
        action="contact",
        person="Sample Friend",
        field="birthday",
        value=value,
        description="Birthday",
        evidence="Happy birthday Sample Friend!",
        confirmed=True,
    )
    assert organize.property_line(p) is None


def test_contact_preserves_photos_and_existing_facts():
    p = Proposal(
        action="contact",
        person="Sample Friend",
        field="birthday",
        value="--02-03",
        description="Birthday",
        evidence="Sample Friend birthday February 3",
        confirmed=True,
    )
    line = organize.property_line(p)
    card = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Sample Friend\r\nPHOTO;ENCODING=b:QUJD\r\n REVG\r\nEND:VCARD\r\n"
    saved = organize.add_fact(card, line, p.person)
    assert saved.replace("BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-03\r\n", "") == card
    assert organize.add_fact(saved, line, p.person) is None
    assert organize.add_fact(card, line, "Different Person") is None


@pytest.mark.parametrize(
    "quote",
    [
        "Happy belated birthday Sample Friend!",
        "Sample Friend’s birthday is October 12. Mira Turner’s birthday is February 3.",
        "Sample Friend birthday October 12",
    ],
)
def test_no_cross_person_birthday(quote):
    p = Proposal(
        action="contact",
        person="Sample Friend",
        field="birthday",
        value="--02-03",
        confirmed=True,
        description="Birthday",
        evidence=quote,
    )
    assert organize.property_line(p) is None


def test_correction_requires_exact_old_value_and_preserves_other_details():
    data = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Sample Friend\r\nitem1.TEL;TYPE=cell:123456\r\nPHOTO;ENCODING=b:QUJD\r\nEND:VCARD\r\n"
    assert organize.add_fact(data, "TEL:654321", "Sample Friend", "111111") is None
    assert organize.add_fact(data, "TEL:654321", "Sample Friend", "123456") == data.replace(
        "123456", "654321"
    )


@pytest.mark.parametrize("invited", [True, False])
def test_external_bookings_and_cancellations(tmp_path, invited):
    from datetime import date
    from zoneinfo import ZoneInfo

    from parallax import mail

    db = Store(tmp_path)
    base = "https://caldav.icloud.com/personal/"
    cfg = {"calendar_url": base, "auto_external": True}
    files = [
        (
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Example//EN\r\nBEGIN:VEVENT\r\nUID:workshop\r\nSUMMARY:Workshop\r\nDTSTART:20310202T190000Z\r\nDTEND:20310202T200000Z\r\n"
            + ("ORGANIZER:mailto:person@example.org\r\n" if invited else "")
            + "END:VEVENT\r\nEND:VCALENDAR\r\n"
        ).encode()
    ]

    def sync():
        rows = mail.events(files[0], base, date(2031, 2, 1), date(2031, 2, 4), ZoneInfo("UTC"))
        for r in rows:
            r["meta"].update(resource=base + "provider.ics", etag="v1")
        db.put(rows, replace_source="Calendar")

    def respond(req):
        if req.method == "GET":
            return httpx.Response(200, content=files[0], headers={"ETag": "v1"})
        assert req.method == "PUT" and not invited and req.headers["if-match"] == "v1"
        files[0] = req.content
        return httpx.Response(204)

    sync()
    row = sources.record(
        "WhatsApp", "sample", 1, datetime.now(UTC), "Sample", "Workshop moved", False
    )
    p = Proposal(
        action="reschedule",
        title="Training",
        description="Moved",
        evidence="Workshop moved",
        confirmed=True,
        previous_start="2031-02-02T19:00:00Z",
        start="2031-02-02T21:00:00Z",
        end="2031-02-02T22:00:00Z",
    )
    with httpx.Client(transport=httpx.MockTransport(respond)) as c:
        assert organize.calendar(c, cfg, db, row, p) == "review"
        p.title = "Workshop"
        assert organize.calendar(c, cfg, db, row, p) == ("personal copy" if invited else "applied")
        sync()
        assert db.search("", "event", 1, 0)[0]["date"].startswith("2031-02-02T21")
        p.action = "cancel"
        p.previous_start = p.start
        assert organize.calendar(c, cfg, db, row, p) == ("personal copy" if invited else "applied")
        sync()
        item = db.search("", "event", 1, 0)[0]
        assert item["date"].startswith("2031-02-02T21") and item["meta"]["end"].startswith(
            "2031-02-02T22"
        )
        assert item["title"].startswith("Cancelled") and item["meta"]["status"] == "cancelled"


def test_contact_correction_cannot_reverse_a_change():
    p = Proposal(
        action="contact",
        person="Example Person",
        field="phone",
        previous_value="123456",
        value="654321",
        confirmed=True,
        description="Update phone",
        evidence="Example Person phone changed from 123456 to 654321",
    )
    assert organize.correction(p)
    p.value, p.previous_value = p.previous_value, p.value
    assert organize.contact(None, {"auto_corrections": True}, p) == "review"
