"""Live iCloud resources. The model selects records, never provider URLs."""

import uuid
from datetime import UTC, date, datetime, timedelta
from urllib.parse import unquote, urlsplit
from zoneinfo import ZoneInfo

import httpx
from icalendar import Calendar, Event

from . import mail
from .mailbox import MailError

CALENDARS = {"primary": "calendar_url", "assistant": "assistant_calendar_url"}


def session(cfg):
    return httpx.Client(auth=(cfg["apple_id"], cfg["app_password"]), timeout=40)


def base(cfg, key):
    if not cfg.get(key):
        raise MailError("Select this iCloud collection during setup.")
    target = mail.url("https://icloud.com/", cfg[key])
    parts = urlsplit(target)
    if not parts.path.endswith("/") or parts.query or parts.fragment or parts.password:
        raise MailError("Check the iCloud collection address.")
    return target


def resource(parent, target):
    target = mail.url(parent, target)
    leaf = unquote(target.removeprefix(parent))
    if (
        not target.startswith(parent)
        or leaf in ("", ".", "..")
        or "/" in leaf
        or "\\" in leaf
        or urlsplit(target).query
        or urlsplit(target).fragment
    ):
        raise MailError("Unexpected iCloud resource.")
    return target


def existing(client, parent, ref):
    meta = ref["meta"]
    target = resource(parent, meta["resource"])
    etag = meta["etag"]
    if not etag or etag.startswith("W/"):
        raise MailError("The provider did not supply a stable version.")
    result = client.get(target)
    if result.status_code in (404, 410) or result.headers.get("etag") != etag:
        raise MailError("This record changed. Search again before editing.")
    result.raise_for_status()
    return target, result.content, {"If-Match": etag}


def write(client, target, guard, content, mime):
    if content is None:
        response = client.delete(target, headers=guard)
    else:
        response = client.put(
            target, headers=guard | {"Content-Type": mime + "; charset=utf-8"}, content=content
        )
    if response.status_code in (409, 412):
        raise MailError("This record changed. Search again before editing.")
    response.raise_for_status()
    if response.status_code not in (200, 201, 204):
        raise MailError("iCloud did not confirm the change. Check before retrying.")
    saved = client.get(target)
    if content is None:
        if saved.status_code not in (404, 410):
            raise MailError("Deletion not verified. Check before retrying.")
        return None
    if saved.status_code != 200 or not saved.headers.get("etag"):
        raise MailError("Cannot verify the saved version. Check before retrying.")
    return saved


def when(value):
    if len(value) == 10:
        return date.fromisoformat(value)
    dt = datetime.fromisoformat(value)
    if not dt.tzinfo or dt.microsecond:
        raise MailError("Use an ISO time with an explicit timezone offset, to whole seconds.")
    return dt.astimezone(UTC)


def assign(component, key, value):
    component.pop(key, None)
    if value is not None and value != "":
        component.add(key, value)


def change_event(event, action, fields):
    if action == "cancel":
        title = str(event.get("SUMMARY", "Event"))
        if not title.startswith("Cancelled · "):
            assign(event, "SUMMARY", "Cancelled · " + title)
        assign(event, "TRANSP", "TRANSPARENT")
        assign(event, "X-BOK-CANCELLED", "TRUE")
        event.subcomponents = [c for c in event.subcomponents if c.name != "VALARM"]
    else:
        if action == "restore":
            if str(event.get("X-BOK-CANCELLED", "")) != "TRUE" and not (
                str(event.get("SUMMARY", "")).startswith("Cancelled · ")
                and str(event.get("TRANSP", "")) == "TRANSPARENT"
            ):
                raise MailError("Select a cancelled entry to reinstate.")
            event.pop("X-BOK-CANCELLED", None)
            assign(
                event, "SUMMARY", str(event.get("SUMMARY", "Event")).removeprefix("Cancelled · ")
            )
            assign(event, "TRANSP", "OPAQUE")
        if "start" in fields or "end" in fields or action == "create":
            if not fields.get("start") or not fields.get("end"):
                raise MailError(
                    "Supply both start and end. Infer a suitable duration from context."
                )
            start, end = when(fields["start"]), when(fields["end"])
            if type(start) != type(end) or end <= start:
                raise MailError("Use an end after the start with matching date or datetime types.")
            event.pop("DURATION", None)
            assign(event, "DTSTART", start)
            assign(event, "DTEND", end)
        if (action == "create" or "title" in fields) and not fields.get("title", "").strip():
            raise MailError("Give this event a title.")
        for name, key in (("title", "SUMMARY"), ("location", "LOCATION"), ("notes", "DESCRIPTION")):
            if name in fields:
                assign(event, key, fields[name])
        if "free" in fields:
            assign(event, "TRANSP", "TRANSPARENT" if fields["free"] else "OPAQUE")
    assign(event, "DTSTAMP", datetime.now(UTC))


def occurrence(cal, entries, slot):
    """Return the exact override or materialise that instance from its live series."""
    import recurring_ical_events

    for ev in entries:
        if "RECURRENCE-ID" in ev and ev["RECURRENCE-ID"].dt == slot:
            return ev
    for ev in recurring_ical_events.of(cal).between(slot, slot + timedelta(days=1)):
        if "RECURRENCE-ID" in ev and ev["RECURRENCE-ID"].dt == slot:
            cal.add_component(ev)
            return ev
    raise MailError("This occurrence changed. Search the series again.")


def event_edit(client, cfg, action, ref=None, role=None, scope=None, **fields):
    if cfg.get("auto_calendar") is not True:
        raise MailError("Calendar changes are disabled.")
    if action == "create":
        if ref or scope:
            raise MailError("Create a new event without an existing id or scope.")
        parent = base(cfg, CALENDARS[role or "primary"])
        uid = str(uuid.uuid4())
        target = parent + uid + ".ics"
        guard = {"If-None-Match": "*"}
        cal = Calendar()
        cal.add("version", "2.0")
        cal.add("prodid", "-//Bok//Calendar//EN")
        event = Event()
        event.add("uid", uid)
        event.add("X-BOK-CREATED", "TRUE")
        cal.add_component(event)
        entries = [event]
    else:
        if not ref or ref["kind"] != "event":
            raise MailError("Use a calendar result id.")
        m = ref["meta"]
        if m["role"] not in CALENDARS or role and role != m["role"]:
            raise MailError("This item is not in the selected calendar role.")
        parent = base(cfg, CALENDARS[m["role"]])
        target, raw, guard = existing(client, parent, ref)
        cal = Calendar.from_ical(raw)
        entries = cal.walk("VEVENT")
        uid = m["uid"]
        if not entries or any(str(e["UID"]) != uid for e in entries):
            raise MailError("This event changed. Search again.")
        if "METHOD" in cal or any("ATTENDEE" in e or "ORGANIZER" in e for e in entries):
            raise MailError(
                "Invitation edits can notify participants. Leave it intact and create a separate personal entry if needed."
            )
        if cfg.get("auto_external") is not True and not any(
            str(e.get("X-BOK-CREATED")) == "TRUE" for e in entries
        ):
            raise MailError("Changes to existing external bookings are disabled.")
        if m.get("recurrence"):
            if scope == "occurrence":
                slot = when(m["recurrence"])
                event = occurrence(cal, entries, slot)
                if action == "delete":
                    master = next(e for e in entries if "RECURRENCE-ID" not in e)
                    cal.subcomponents.remove(event)
                    master.add("EXDATE", event["RECURRENCE-ID"].dt)
                entries = [event]
            elif scope != "series":
                raise MailError("Choose scope occurrence or series for a recurring event.")
            elif ("start" in fields or "end" in fields) and len(entries) > 1:
                raise MailError(
                    "This series has individual overrides. Change individual occurrences."
                )
        elif len(entries) != 1 or scope:
            raise MailError("Check the event's recurrence scope.")
    if action == "delete" and scope != "occurrence":
        write(client, target, guard, None, "text/calendar")
        return {"deleted": True}
    if action != "delete":
        for event in entries:
            change_event(event, action, fields)
    saved = write(client, target, guard, cal.to_ical(), "text/calendar")
    actual = Calendar.from_ical(saved.content).walk("VEVENT")

    def signature(ev):
        return (
            str(ev["UID"]),
            ev.start,
            ev.end,
            *(str(ev.get(k, "")) for k in ("SUMMARY", "LOCATION", "DESCRIPTION", "TRANSP")),
            ev["RECURRENCE-ID"].dt if "RECURRENCE-ID" in ev else None,
        )

    if action == "delete":
        check = Calendar.from_ical(saved.content)
        import recurring_ical_events

        if any(
            "RECURRENCE-ID" in e and e["RECURRENCE-ID"].dt == slot
            for e in recurring_ical_events.of(check).between(slot, slot + timedelta(days=1))
        ):
            raise MailError("Deletion not verified. Recheck the occurrence.")
        return {"deleted": True}
    if (
        not {signature(e) for e in entries}.issubset({signature(e) for e in actual})
        or action == "cancel"
        and any(e.walk("VALARM") for e in actual if signature(e) in {signature(x) for x in entries})
    ):
        raise MailError("The saved event differs. Check Calendar before retrying.")
    return {
        "saved": True,
        "role": role or (ref["meta"]["role"] if ref else "primary"),
        "title": str(entries[0]["SUMMARY"]),
        "start": entries[0].start.isoformat(),
        "end": entries[0].end.isoformat(),
    }


def read_event(client, cfg, ref):
    m = ref["meta"]
    parent = m["resource"].rsplit("/", 1)[0] + "/"
    _, raw, _ = existing(client, parent, ref)
    day = date.fromisoformat(ref["date"][:10])
    rows = mail.events(
        raw,
        parent,
        day - timedelta(days=1),
        day + timedelta(days=2),
        ZoneInfo(cfg.get("timezone", "UTC")),
    )
    for row in rows:
        if row["meta"]["uid"] == m["uid"] and row["meta"]["recurrence"] == m.get("recurrence"):
            row["meta"].update(m)
            row["id"] = ref["id"]
            return row
    raise MailError("This calendar entry changed. Search again.")
