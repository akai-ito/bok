"""Synthetic iCloud collections. No invitations or network requests."""

import json
from xml.sax.saxutils import escape

import httpx
import pytest
from icalendar import Calendar
from PIL import Image

from parallax import mail, organize, tools, tools_contacts, tools_files
from parallax.mailbox import MailError
from parallax.store import Store

HOME = "https://caldav.icloud.com/"
CONFIG = {
    "apple_id": "example@example.org",
    "app_password": "example",
    "calendar_url": HOME + "primary/",
    "assistant_calendar_url": HOME + "notes/",
    "addressbook_url": HOME + "cards/",
    "auto_calendar": True,
    "auto_contacts": True,
    "auto_external": True,
}
ICAL = """BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Example//EN
BEGIN:VEVENT
UID:entry
SUMMARY:Workshop
DTSTART:20310506T190000Z
DTEND:20310506T200000Z
LOCATION:Gallery
DESCRIPTION:Bring notebook
BEGIN:VALARM
TRIGGER:-PT15M
ACTION:DISPLAY
DESCRIPTION:Reminder
END:VALARM
END:VEVENT
END:VCALENDAR
"""
VCARD = """BEGIN:VCARD
VERSION:3.0
UID:person
FN:Sample Friend
N:Friend;Sample;;;
item1.TEL;TYPE=CELL:12345
item1.X-ABLabel:My mobile
TEL;TYPE=HOME:67890
X-KEEP:Existing extension
END:VCARD
"""


class DAV:
    def __init__(self):
        self.files = {}
        self.writes = []
        self.etag = '"v1"'
        self.diverge = False

    def request(self, req):
        path = req.url.path
        if req.method == "GET":
            if path not in self.files:
                return httpx.Response(404)
            raw = self.files[path]
            if self.diverge:
                raw = raw.replace(b"Workshop", b"Another event")
            return httpx.Response(200, content=raw, headers={"etag": self.etag})
        if req.method == "PROPFIND":
            if path == "/":
                body = (
                    "<d:current-user-principal><d:href>/user/</d:href></d:current-user-principal>"
                )
            elif path == "/user/":
                body = "<c:calendar-home-set><d:href>/calendars/</d:href></c:calendar-home-set>"
            else:
                assert path == "/calendars/"
                body = "".join(
                    f"<d:response><d:href>/{name}/</d:href><d:propstat><d:prop>"
                    "<d:resourcetype><c:calendar/></d:resourcetype></d:prop>"
                    "<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
                    for name in ("primary", "notes", "readonly")
                )
        elif req.method == "REPORT":
            element = "a:address-data" if path == "/cards/" else "c:calendar-data"
            body = "".join(
                f"<d:response><d:href>{name}</d:href><d:propstat><d:prop><d:getetag>{self.etag}</d:getetag>"
                f"<{element}>{escape(raw.decode())}</{element}></d:prop><d:status>HTTP/1.1 200 OK</d:status>"
                "</d:propstat></d:response>"
                for name, raw in self.files.items()
                if name.startswith(path)
            )
        else:
            self.writes.append((req.method, path))
            if path in self.files:
                assert req.headers["if-match"] == self.etag
            else:
                assert req.headers["if-none-match"] == "*"
            if req.method == "DELETE":
                del self.files[path]
            else:
                assert req.method == "PUT"
                self.files[path] = req.content
            self.etag = f'"v{1 + len(self.writes)}"'
            return httpx.Response(204)
        return httpx.Response(
            207,
            text='<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" '
            'xmlns:a="urn:ietf:params:xml:ns:carddav">' + body + "</d:multistatus>",
        )


@pytest.fixture()
def cloud(tmp_path, monkeypatch):
    path = tmp_path / "icloud.json"
    path.write_text(json.dumps(CONFIG))
    path.chmod(0o600)
    server = DAV()
    client = httpx.Client
    monkeypatch.setattr(
        mail.httpx,
        "Client",
        lambda **kwargs: client(transport=httpx.MockTransport(server.request), **kwargs),
    )
    db = Store(tmp_path)

    def run(name, **args):
        result = tools.execute(tmp_path, db, name, args)
        if name == "search_sources":
            assert result["errors"] == []
            return result["items"]
        return result

    return server, run


def agenda(run):
    return run("search_sources", source="calendar", start="2031-05-01", end="2031-06-01")


def test_calendar_roles_are_separate_and_cancel_remains_visible(cloud):
    _, run = cloud
    data = {
        "title": "Workshop",
        "start": "2031-05-06T19:00:00+01:00",
        "end": "2031-05-06T21:00:00+01:00",
    }
    assert run("calendar_event", action="create", role="assistant", **data)["saved"]
    assert run("calendar_event", action="create", **data)["saved"]
    rows = agenda(run)
    assert {r["role"] for r in rows} == {"primary", "assistant"}
    primary = next(r for r in rows if r["role"] == "primary")
    assert run("open_item", id=primary["id"])["title"] == "Workshop"
    with pytest.raises(MailError, match="role"):
        run("calendar_event", action="cancel", id=primary["id"], role="assistant")
    assert run("calendar_event", action="cancel", id=primary["id"])["saved"]
    rows = agenda(run)
    assert [(r["role"], r["status"]) for r in rows if r["title"].startswith("Cancelled")] == [
        ("primary", "cancelled")
    ]
    assert next(r for r in rows if r["role"] == "assistant")["title"] == "Workshop"


def test_existing_booking_time_change_external_permission_version_and_delete(tmp_path, cloud):
    server, run = cloud
    server.files["/primary/old.ics"] = ICAL.encode()
    server.files["/readonly/other.ics"] = ICAL.encode()
    row = next(r for r in agenda(run) if r["role"] == "other")
    with pytest.raises(MailError, match="role"):
        run("calendar_event", action="delete", id=row["id"])
    key = next(r for r in agenda(run) if r["role"] == "primary")["id"]
    path = tmp_path / "icloud.json"
    path.write_text(json.dumps(CONFIG | {"auto_external": False}))
    with pytest.raises(MailError, match="external"):
        run("calendar_event", action="update", id=key, notes="Unclear")
    path.write_text(json.dumps(CONFIG))
    assert not server.writes
    assert run(
        "calendar_event",
        action="update",
        id=key,
        start="2031-05-06T17:15:00Z",
        end="2031-05-06T18:00:00Z",
        notes="Confirmed",
    )["saved"]
    updated = next(r for r in agenda(run) if r["role"] == "primary")
    assert "Confirmed" in updated["body"] and updated["date"].startswith("2031-05-06T17:15")
    with pytest.raises(MailError, match="changed"):
        run("calendar_event", action="cancel", id=key)
    assert run("calendar_event", action="cancel", id=updated["id"])["saved"]
    event = Calendar.from_ical(server.files["/primary/old.ics"]).walk("VEVENT")[0]
    assert not event.walk("VALARM")
    assert str(event["TRANSP"]) == "TRANSPARENT"
    latest = next(r for r in agenda(run) if r["role"] == "primary")
    assert run("calendar_event", action="delete", id=latest["id"]) == {"deleted": True}
    assert set(server.files) == {"/readonly/other.ics"}


def test_no_scheduling_notifications_or_false_confirmation(cloud):
    server, run = cloud
    server.files["/primary/old.ics"] = ICAL.replace(
        "SUMMARY:", "ATTENDEE:mailto:other@example.org\nSUMMARY:"
    ).encode()
    key = agenda(run)[0]["id"]
    with pytest.raises(MailError, match="notify"):
        run("calendar_event", action="cancel", id=key)
    assert not server.writes
    server.diverge = True
    with pytest.raises(MailError, match="differs"):
        run(
            "calendar_event",
            action="create",
            title="Workshop",
            start="2031-05-03",
            end="2031-05-04",
        )


@pytest.mark.parametrize("action", ["update", "cancel", "delete"])
def test_one_occurrence_leaves_others_intact(cloud, action):
    server, run = cloud
    server.files["/primary/repeat.ics"] = ICAL.replace(
        "SUMMARY:", "RRULE:FREQ=WEEKLY;COUNT=3\nSUMMARY:"
    ).encode()
    key = agenda(run)[1]["id"]
    with pytest.raises(MailError, match="scope"):
        run("calendar_event", action=action, id=key)
    extra = {"title": "Moved"} if action == "update" else {}
    run("calendar_event", action=action, id=key, scope="occurrence", **extra)
    rows = agenda(run)
    assert len(rows) == (2 if action == "delete" else 3)
    assert sum(row["title"] == "Workshop" for row in rows) == 2


def test_contact_corrections_preserve_unknown_fields_and_labels(tmp_path, cloud):
    server, run = cloud
    server.files["/cards/item.vcf"] = VCARD.encode()
    key = run("search_sources", source="contacts", query="Sample")[0]["id"]
    with pytest.raises(MailError, match="missing"):
        run(
            "contact_card",
            action="update",
            id=key,
            changes=[{"field": "phone", "previous": "222", "value": "333"}],
        )
    assert not server.writes
    changes = [
        {"field": "phone", "previous": "12345", "value": "222"},
        {"field": "birthday", "value": "--02-03"},
        {"field": "note", "value": "Line one\nEMAIL:in note only"},
    ]
    run("contact_card", action="update", id=key, changes=changes)
    text = server.files["/cards/item.vcf"].decode()
    assert "item1.TEL;TYPE=CELL:222" in text and "item1.X-ABLabel:My mobile" in text
    assert "X-KEEP:Existing extension" in text and "TEL;TYPE=HOME:67890" in text
    assert "BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-03" in text
    assert "\nEMAIL:" not in text
    with pytest.raises(MailError, match="changed"):
        run("contact_card", action="delete", id=key)
    key = run("search_sources", source="contacts")[0]["id"]
    data = run("open_item", id=key)
    assert any(x["value"] == "--02-03" for x in data["fields"])
    run("contact_card", action="update", id=key, changes=[{"field": "birthday", "value": ""}])
    assert b"BDAY:" not in server.files["/cards/item.vcf"]


def test_photo_roundtrip_and_delete(tmp_path, cloud):
    server, run = cloud
    (tmp_path / "workspace").mkdir()
    Image.new("RGB", (40, 40)).save(tmp_path / "workspace" / "photo.png")
    changes = [
        {"field": "name", "value": "Sample Friend"},
        {"field": "photo", "value": "photo.png"},
    ]
    assert run("contact_card", action="create", changes=changes)["saved"]
    key = run("search_sources", source="contacts")[0]["id"]
    photo = run("open_item", id=key, part=0)
    assert photo["mime"] == "image/jpeg"
    assert tools_files.load(tmp_path, photo["path"], 10000).startswith(b"\xff\xd8")
    assert run("contact_card", action="delete", id=key)["deleted"]
    assert not server.files


@pytest.mark.parametrize("invalid", ["--02-31", "--02-03\nADR:bad", "2025-13-01"])
def test_birthdays_are_dates_not_instructions(tmp_path, invalid):
    with pytest.raises((MailError, ValueError)):
        tools_contacts.edit(tmp_path, ["END:VCARD"], {"field": "birthday", "value": invalid})


def test_dav_resource_stays_in_selected_collection():
    for bad in ("../other/item", "%2e%2e%2Fother", "https://icloud.com/other/item", "file?x"):
        with pytest.raises(MailError):
            organize.resource(CONFIG["calendar_url"], bad)


def test_library_dates_live_joins_local_training_and_hides_stale_calendar(tmp_path, cloud):
    from datetime import date

    server, _ = cloud
    db = Store(tmp_path)
    row = {
        "kind": "event",
        "id": "previous",
        "title": "Old title",
        "body": "",
        "source": "Calendar",
        "date": "2031-05-03",
    }
    db.put([row, row | {"kind": "workout", "id": "local", "title": "Walk", "source": "Workouts"}])
    server.files["/primary/real.ics"] = ICAL.encode()
    result = tools.library_dates(tmp_path, db, date(2031, 5, 1), date(2031, 5, 20))
    assert [r["title"] for r in result] == ["Walk", "Workshop"]
    assert tools.library_item(tmp_path, db, result[-1]["id"])["title"] == "Workshop"


@pytest.mark.parametrize("timezone", ["Europe/London", "America/Los_Angeles"])
def test_all_day_uses_local_day_and_not_neighbouring_dates(tmp_path, cloud, timezone):
    server, run = cloud
    path = tmp_path / "icloud.json"
    path.write_text(json.dumps(CONFIG | {"timezone": timezone}))
    server.files["/primary/day.ics"] = (
        ICAL.replace("DTSTART:20310506T190000Z", "DTSTART;VALUE=DATE:20310506")
        .replace("DTEND:20310506T200000Z", "DTEND;VALUE=DATE:20310507")
        .encode()
    )
    for day in (5, 6, 7):
        rows = run(
            "search_sources", source="calendar", start=f"2031-05-0{day}", end=f"2031-05-0{day + 1}"
        )
        assert len(rows) == int(day == 6)


def test_quiet_calendar_context_has_no_alarm_or_busy_time(cloud):
    server, run = cloud
    result = run(
        "calendar_event",
        action="create",
        role="assistant",
        title="Account closure",
        start="2031-05-09",
        end="2031-05-10",
        free=True,
    )
    assert result["saved"] and result["role"] == "assistant"
    (row,) = agenda(run)
    run("calendar_event", action="update", id=row["id"], start="2031-05-10", end="2031-05-11")
    (resource,) = server.files
    assert resource.startswith("/notes/")
    (event,) = Calendar.from_ical(server.files[resource]).walk("VEVENT")
    assert str(event["TRANSP"]) == "TRANSPARENT"
    assert not event.walk("VALARM")
    assert event.start.isoformat() == "2031-05-10"
