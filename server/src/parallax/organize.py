"""Guarded iCloud changes. Targets come from private config or prior verified writes."""

import json
import re
from datetime import UTC, date, datetime, timedelta
from urllib.parse import urlsplit
from xml.sax.saxutils import escape

import httpx
from icalendar import Calendar, Event

from .mail import DAV, checked_responses, dav, identifier, url

CARD = "{urn:ietf:params:xml:ns:carddav}"


def collection(cfg, key):
    target = url("https://icloud.com/", cfg[key])
    parts = urlsplit(target)
    if not parts.path.endswith("/") or parts.query or parts.fragment or parts.password:
        raise ValueError("Check the iCloud collection address.")
    return target


def instant(value):
    if value:
        try:
            parsed = datetime.fromisoformat(value)
            if parsed.tzinfo and not parsed.microsecond:
                return parsed.astimezone(UTC)
        except ValueError:
            return None
    return None


def scope(row):
    meta = row["meta"]
    if row["kind"] == "message":
        return identifier(row["source"], meta["chat"])
    chain = meta.get("references") or [meta.get("messageID")]
    return identifier(meta["account"], chain[0]) if chain[0] else None


def calendar(client, cfg, db, row, p):
    base = collection(cfg, "calendar_url")
    origin = scope(row)
    if not origin:
        return "review"
    group = identifier(base, origin)
    start, end = instant(p.start), instant(p.end)
    if p.action != "cancel" and (
        not start or not end or not start < end <= start + timedelta(days=30)
    ):
        return "review"
    if p.action == "create":
        if not p.title or not p.title.strip():
            return "review"
        # A second channel or an existing imported booking may describe the same appointment.
        with db.db() as conn:
            duplicate = conn.execute(
                """SELECT 1 FROM records WHERE kind='event'
                 AND unixepoch(date)=unixepoch(?) AND lower(title)=lower(?)""",
                (start.isoformat(), p.title),
            ).fetchone()
            prior = conn.execute(
                "SELECT 1 FROM booked WHERE origin=? AND start=?", (group, start.isoformat())
            ).fetchone()
        if duplicate or prior:
            return "review"
        uid = identifier("appointment", group, start.isoformat())
        target = base + uid + ".ics"
        cal = Calendar()
        cal.add("version", "2.0")
        cal.add("prodid", "-//Bok//Calendar//EN")
        event = Event()
        event.add("uid", uid)
        event.add("summary", p.title)
        cal.add_component(event)
        guard = {"If-None-Match": "*"}
    else:
        before = instant(p.previous_start)
        if not before:
            return "review"
        with db.db() as conn:
            links = conn.execute(
                "SELECT uid,etag FROM booked WHERE origin=? AND start=?",
                (group, before.isoformat()),
            ).fetchall()
        if len(links) != 1:
            return "review"
        uid, etag = links[0]
        target = base + uid + ".ics"
        current = client.get(target)
        if current.status_code in (404, 410):
            return "review"
        current.raise_for_status()
        if not etag or current.headers.get("etag") != etag:
            return "review"
        cal = Calendar.from_ical(current.content)
        events = cal.walk("VEVENT")
        if len(events) != 1 or str(events[0]["uid"]) != uid:
            return "review"
        event = events[0]
        if event.start != before or any(
            k in event for k in ("ATTENDEE", "ORGANIZER", "RRULE", "RECURRENCE-ID")
        ):
            return "review"
        guard = {"If-Match": etag}
    if p.action == "cancel":
        response = client.delete(target, headers=guard)
    else:
        for key in ["DTSTART", "DTEND", "DTSTAMP", "DURATION"]:
            event.pop(key, None)
        event.add("dtstart", start)
        event.add("dtend", end)
        event.add("dtstamp", datetime.now(UTC))
        if p.location:
            event.pop("LOCATION", None)
            event.add("location", p.location)
        response = client.put(
            target,
            headers={**guard, "Content-Type": "text/calendar; charset=utf-8"},
            content=cal.to_ical(),
        )
    if response.status_code in (409, 412):
        return "review"
    response.raise_for_status()
    if response.status_code not in (200, 201, 204):
        raise ValueError("Unconfirmed calendar change.")
    with db.db() as conn:
        if p.action == "cancel":
            conn.execute("DELETE FROM booked WHERE uid=?", (uid,))
        else:
            saved = client.get(target)
            saved.raise_for_status()
            entries = Calendar.from_ical(saved.content).walk("VEVENT")
            if (
                len(entries) != 1
                or str(entries[0]["uid"]) != uid
                or entries[0].start != start
                or entries[0].end != end
                or not saved.headers.get("etag")
            ):
                raise ValueError("Calendar did not confirm the requested event.")
            conn.execute(
                "INSERT OR REPLACE INTO booked VALUES(?,?,?,?)",
                (uid, group, start.isoformat(), saved.headers["etag"]),
            )
    return "applied"


def property_line(p):
    fields = {
        "email": "EMAIL",
        "phone": "TEL",
        "company": "ORG",
        "job": "TITLE",
        "website": "URL",
        "nickname": "NICKNAME",
        "birthday": "BDAY",
    }
    name = fields.get(p.field)
    value = p.value
    if not name or not value or len(value.encode()) > 60 or any(ord(c) < 32 for c in value):
        return None
    if name == "BDAY":
        if re.fullmatch(r"--\d\d-\d\d", value):
            name = "BDAY;X-APPLE-OMIT-YEAR=1604"
            value = "1604" + value[1:]
        elif not re.fullmatch(r"\d{4}-\d\d-\d\d", value) or value[:4] not in p.evidence:
            return None
        try:
            if date.fromisoformat(value) > date.today():
                return None
        except ValueError:
            return None
    elif value.casefold() not in p.evidence.casefold():
        return None
    if name == "EMAIL" and not re.fullmatch(r"[^@\s]+@[^@\s]+", value):
        return None
    if name == "TEL" and not re.fullmatch(r"[+() 0-9.-]{6,}", value):
        return None
    if name == "URL" and not value.startswith("https://"):
        return None
    return name + ":" + value.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,")


def add_fact(card, line, person):
    unfolded = re.sub(r"\r?\n[ \t]", "", card)
    rows = unfolded.splitlines()
    names = [s.partition(":")[2] for s in rows if s.upper().startswith(("FN:", "FN;"))]
    if (
        len(names) != 1
        or names[0].casefold() != person.casefold()
        or rows.count("BEGIN:VCARD") != 1
        or rows[-1] != "END:VCARD"
        or "VERSION:3.0" not in rows
    ):
        return None
    key = line.split(":")[0].split(";")[0]
    if any(s.split(":", 1)[0].split(";")[0].split(".")[-1].upper() == key for s in rows):
        return None
    # Preserve unmodified folded properties including labels, unknown fields and photo bytes.
    return card[: card.rindex("END:VCARD")] + line + "\r\nEND:VCARD\r\n"


def contact(client, cfg, p):
    line = property_line(p)
    person = p.person
    if (
        not line
        or not person
        or len(person.split()) < 2
        or person.casefold() not in p.evidence.casefold()
    ):
        return "review"
    base = collection(cfg, "addressbook_url")
    query = f"""<c:addressbook-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">
    <d:prop><d:getetag/><c:address-data/></d:prop><c:filter><c:prop-filter name="FN">
    <c:text-match collation="i;unicode-casemap" match-type="equals">{escape(person)}</c:text-match>
    </c:prop-filter></c:filter></c:addressbook-query>"""
    base, root = dav(client, "REPORT", base, query, 1)
    matches = list(checked_responses(root, CARD + "address-data"))
    if len(matches) != 1:
        return "review"
    result = matches[0]
    target = url(base, result.findtext(DAV + "href"))
    if not target.startswith(base) or not target.endswith(".vcf"):
        return "review"
    etag = result.findtext(".//" + DAV + "getetag")
    if not etag or etag.startswith("W/"):
        return "review"
    response = client.get(target)
    response.raise_for_status()
    if response.headers.get("etag") != etag:
        return "review"
    updated = add_fact(response.content.decode("utf-8"), line, person)
    if not updated:
        return "review"
    result = client.put(
        target,
        content=updated.encode(),
        headers={"If-Match": etag, "Content-Type": "text/vcard; charset=utf-8"},
    )
    if result.status_code in (409, 412):
        return "review"
    result.raise_for_status()
    if result.status_code not in (200, 204):
        raise ValueError("Unconfirmed contact update.")
    return "applied"


def apply(home, db, row, p):
    path = home / "icloud.json"
    if not path.is_file():
        return "review"
    cfg = json.loads(path.read_text())
    key = "auto_contacts" if p.action == "contact" else "auto_calendar"
    if cfg.get(key) is not True:
        return "review"
    if path.stat().st_mode & 0o077:
        raise PermissionError("Account file must be private.")
    with httpx.Client(auth=(cfg["apple_id"], cfg["app_password"]), timeout=30) as client:
        if p.action == "contact":
            return contact(client, cfg, p)
        return calendar(client, cfg, db, row, p)
