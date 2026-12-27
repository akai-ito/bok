"""Guarded iCloud changes. Targets come from private config or prior verified writes."""

import json
import re
from datetime import UTC, date, datetime, timedelta
from urllib.parse import urlsplit
from xml.sax.saxutils import escape

import httpx
from icalendar import Calendar, Event

from .evidence import day_in, norm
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


def local_invitation(conn, row):
    # Organizer-owned invitations are never sent back over CalDAV.
    meta = row["meta"]
    if not meta.get("resource") or not meta.get("etag"):
        return
    key = "invitation." + identifier(meta["resource"], meta["uid"])
    saved = conn.execute("SELECT value FROM preferences WHERE key=?", (key,)).fetchone()
    if not saved:
        return
    change = json.loads(saved[0])
    if change["etag"] != meta["etag"]:
        conn.execute("DELETE FROM preferences WHERE key=?", (key,))
        return
    meta["originalStart"] = row["date"]
    meta["change"] = "Personal change in Bok. The organizer's invitation is unchanged."
    if change["action"] == "cancel":
        row["title"] = "Cancelled · " + row["title"]
        meta["status"] = "cancelled"
    row["date"] = change["start"]
    meta["end"] = change["end"]
    at, until = row["date"], meta["end"]
    row["body"] = "\n".join(
        x
        for x in (
            at[11:16] + " – " + until[11:16],
            change.get("location"),
            meta["change"],
            meta["status"].capitalize(),
        )
        if x
    )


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
    title = norm(p.title or "")
    if not title:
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
                "SELECT 1 FROM booked WHERE start=?", (start.isoformat(),)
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
            # Only locally imported resources may supply a target. A model never chooses a URL.
            imported = conn.execute(
                """SELECT title,meta FROM records WHERE kind='event'
                   AND unixepoch(date)=unixepoch(?)""",
                (before.isoformat(),),
            ).fetchall()
            if (
                p.action == "reschedule"
                and start != before
                and (
                    conn.execute(
                        "SELECT 1 FROM booked WHERE start=?", (start.isoformat(),)
                    ).fetchone()
                    or conn.execute(
                        "SELECT 1 FROM records WHERE kind='event' AND unixepoch(date)=unixepoch(?)",
                        (start.isoformat(),),
                    ).fetchone()
                )
            ):
                return "review"
        matches = [json.loads(r["meta"]) for r in imported if norm(r["title"]) == title]
        if len(matches) > 1 or len(links) > 1:
            return "review"
        if links:
            uid, etag = links[0]
            target = base + uid + ".ics"
            if matches and matches[0].get("uid") != uid:
                return "review"
        elif cfg.get("auto_external") is True and len(matches) == 1:
            original = matches[0]
            uid, etag, target = (original.get(k) for k in ("uid", "etag", "resource"))
            if not uid or not target or not target.startswith(base) or url(base, target) != target:
                return "review"
            if any(x in target[len(base) :] for x in ("/", "..", "?", "#", "%2f")):
                return "review"
        else:
            return "review"
        if not etag or etag.startswith("W/"):
            return "review"
        current = client.get(target)
        if current.status_code in (404, 410):
            return "review"
        current.raise_for_status()
        if not etag or current.headers.get("etag") != etag:
            return "review"
        cal = Calendar.from_ical(current.content)
        entries = cal.walk("VEVENT")
        if len(entries) != 1 or str(entries[0]["uid"]) != uid:
            return "review"
        event = entries[0]
        if (
            event.start
            != (
                instant(matches[0]["originalStart"])
                if matches and matches[0].get("originalStart")
                else before
            )
            or norm(str(event.get("summary", ""))) != title
            or "METHOD" in cal
            or any(k in event for k in ("RRULE", "RDATE", "EXDATE", "RECURRENCE-ID"))
        ):
            return "review"
        if "ATTENDEE" in event or "ORGANIZER" in event:
            if cfg.get("auto_external") is not True or len(matches) != 1:
                return "review"
            with db.db() as conn:
                conn.execute("BEGIN IMMEDIATE")
                found = conn.execute(
                    "SELECT * FROM records WHERE kind='event' AND json_extract(meta,'$.resource')=?",
                    (target,),
                ).fetchall()
                if len(found) != 1:
                    return "review"
                item = db.unpack(found[0])
                if item["meta"].get("etag") != etag or instant(item["date"]) != before:
                    return "review"
                patch = {
                    "etag": etag,
                    "action": p.action,
                    "start": item["date"] if p.action == "cancel" else p.start,
                    "end": item["meta"]["end"] if p.action == "cancel" else p.end,
                    "location": p.location or str(event.get("LOCATION", "")),
                }
                conn.execute(
                    "INSERT OR REPLACE INTO preferences VALUES(?,?)",
                    ("invitation." + identifier(target, uid), json.dumps(patch)),
                )
                if item["meta"].get("originalStart"):
                    item["date"] = item["meta"]["originalStart"]
                local_invitation(conn, item)
                conn.execute(
                    "UPDATE records SET date=?,body=?,title=?,meta=? WHERE id=?",
                    (
                        item["date"],
                        item["body"],
                        item["title"],
                        json.dumps(item["meta"]),
                        item["id"],
                    ),
                )
            return "personal copy"
        guard = {"If-Match": etag}
    if p.action == "cancel":
        # STATUS:CANCELLED is hidden by calendar readers. Keep a visible, free, silent record.
        start, end = event.start, event.end
        if not isinstance(end, datetime) or end <= start:
            return "review"
        event["SUMMARY"] = "Cancelled · " + str(event["summary"])
        event["TRANSP"] = "TRANSPARENT"
        event["X-BOK-CANCELLED"] = "TRUE"
        event.subcomponents = [child for child in event.subcomponents if child.name != "VALARM"]
    else:
        for key in ["DTSTART", "DTEND", "DURATION"]:
            event.pop(key, None)
        event.add("dtstart", start)
        event.add("dtend", end)
        if p.location:
            event.pop("LOCATION", None)
            event.add("location", p.location)
    event.pop("DTSTAMP", None)
    event.add("dtstamp", datetime.now(UTC))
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
    saved = client.get(target)
    saved.raise_for_status()
    entries = Calendar.from_ical(saved.content).walk("VEVENT")
    if (
        len(entries) != 1
        or str(entries[0]["uid"]) != uid
        or entries[0].start != start
        or entries[0].end != end
        or str(entries[0]["summary"]) != str(event["summary"])
        or not saved.headers.get("etag")
        or (
            p.action == "cancel"
            and (str(entries[0].get("TRANSP")) != "TRANSPARENT" or entries[0].walk("VALARM"))
        )
    ):
        raise ValueError("Calendar did not confirm the requested event.")
    from zoneinfo import ZoneInfo

    from .mail import events

    zone = ZoneInfo(cfg.get("timezone", "UTC"))
    with db.db() as conn:
        if p.action in {"cancel", "reschedule"}:
            conn.execute(
                "DELETE FROM records WHERE kind='event' AND json_extract(meta,'$.resource')=?",
                (target,),
            )
        if p.action == "cancel":
            conn.execute("DELETE FROM booked WHERE uid=?", (uid,))
        elif target == base + uid + ".ics":
            conn.execute(
                "INSERT OR REPLACE INTO booked VALUES(?,?,?,?)",
                (uid, group, start.isoformat(), saved.headers["etag"]),
            )
        for item in events(
            saved.content, base, start - timedelta(days=1), end + timedelta(days=1), zone
        ):
            item["meta"].update(resource=target, etag=saved.headers["etag"])
            conn.execute(
                "INSERT OR REPLACE INTO records VALUES(?,?,?,?,?,?,?)",
                (
                    item["id"],
                    "event",
                    item["title"],
                    item["body"],
                    item["date"],
                    "Calendar",
                    json.dumps(item["meta"]),
                ),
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
        "address": "ADR",
        "department": "X-DEPARTMENT",
        "note": "NOTE",
    }
    name = fields.get(p.field)
    value = p.value
    if not name or not value or len(value.encode()) > 60 or any(ord(c) < 32 for c in value):
        return None
    if name == "BDAY":
        if (
            not p.person
            or norm(p.person) not in norm(p.evidence)
            or norm(p.evidence).count("birthday") != 1
            or re.search(r"[;!?\n]|\.\s|\b(belated|and|or|not|maybe)\b", norm(p.evidence))
        ):
            return None
        if re.fullmatch(r"--\d\d-\d\d", value):
            name = "BDAY;X-APPLE-OMIT-YEAR=1604"
            value = "1604" + value[1:]
        elif not re.fullmatch(r"\d{4}-\d\d-\d\d", value) or value[:4] not in p.evidence:
            return None
        try:
            day = date.fromisoformat(value)
            if not day_in(
                day, p.evidence, year=not p.value.startswith("--")
            ) or "birthday" not in norm(p.evidence):
                return None
            if day > date.today():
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
    return (
        name
        + (":;;" if name == "ADR" else ":")
        + value.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,")
    )


def add_fact(card, line, person, previous=None):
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
    existing = [s for s in rows if s.split(":", 1)[0].split(";")[0].split(".")[-1].upper() == key]
    if previous:
        if (
            len(existing) != 1
            or existing[0].partition(":")[2] != previous
            or existing[0] not in card
        ):
            return None
        if key in {"BDAY", "PHOTO", "ADR"}:
            return None
        # Keep labels and property groups when correcting one unambiguous value.
        start = existing[0].partition(":")[0] + ":"
        return card.replace(existing[0], start + line.partition(":")[2], 1)
    if existing:
        return None
    # Preserve unmodified folded properties including labels, unknown fields and photo bytes.
    return card[: card.rindex("END:VCARD")] + line + "\r\nEND:VCARD\r\n"


def correction(p):
    if not p.value or not p.previous_value or norm(p.value) == norm(p.previous_value):
        return False
    old, new = re.escape(norm(p.previous_value)), re.escape(norm(p.value))
    return bool(
        re.search(
            rf"\b(?:(?:changed|corrected) from {old} to {new}|replace {old} with {new})(?!\w)",
            norm(p.evidence),
        )
    )


def contact(client, cfg, p, photo=None):
    line = photo if p.field == "photo" else property_line(p)
    if p.previous_value and (cfg.get("auto_corrections") is not True or not correction(p)):
        return "review"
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
    if (
        not matches
        and cfg.get("auto_create_contacts") is True
        and not p.previous_value
        and p.field in {"phone", "email"}
        and re.fullmatch(r"[\w .’'-]{3,60}", person)
    ):
        uid = identifier("contact", base, norm(person))
        first, _, last = person.rpartition(" ")
        card = f"BEGIN:VCARD\r\nVERSION:3.0\r\nUID:{uid}\r\nFN:{person}\r\nN:{last};{first};;;\r\n{line}\r\nEND:VCARD\r\n"
        response = client.put(
            base + uid + ".vcf",
            content=card.encode(),
            headers={"If-None-Match": "*", "Content-Type": "text/vcard; charset=utf-8"},
        )
        if response.status_code in (409, 412):
            return "review"
        response.raise_for_status()
        return "applied" if response.status_code in (201, 204) else "review"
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
    updated = add_fact(response.content.decode("utf-8"), line, person, p.previous_value)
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
            photo = None
            if p.field == "photo":
                if (
                    cfg.get("auto_photos") is not True
                    or row["kind"] != "mail"
                    or not p.value
                    or p.value not in p.evidence
                    or p.evidence not in row["body"]
                    or "photo" not in norm(p.evidence)
                ):
                    return "review"
                from . import mail_drafts, mailbox

                account = mailbox.account(home, row["meta"]["provider"])
                with mailbox.session(home, account) as box:
                    parts = mail_drafts.parts(mail_drafts.original(box, account, row))
                images = [
                    part
                    for part in parts.values()
                    if part.get_content_maintype() == "image" and part.get_filename() == p.value
                ]
                if len(images) != 1:
                    return "review"
                encoded = mail_drafts.attachment(images[0])["image"]
                photo = "PHOTO;ENCODING=b;TYPE=JPEG:" + encoded
                photo = "\r\n ".join(photo[i : i + 72] for i in range(0, len(photo), 72))
            return contact(client, cfg, p, photo)
        return calendar(client, cfg, db, row, p)
