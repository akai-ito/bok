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
        assert not files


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
        evidence="Happy birthday Sample Friend!",
        confirmed=True,
    )
    line = organize.property_line(p)
    card = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Sample Friend\r\nPHOTO;ENCODING=b:QUJD\r\n REVG\r\nEND:VCARD\r\n"
    saved = organize.add_fact(card, line, p.person)
    assert saved.replace("BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-03\r\n", "") == card
    assert organize.add_fact(saved, line, p.person) is None
    assert organize.add_fact(card, line, "Different Person") is None
