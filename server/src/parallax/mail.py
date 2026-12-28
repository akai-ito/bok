"""Mail parsing and iCloud CalDAV import."""

import email
import email.policy
import hashlib
import re
from datetime import UTC, datetime, timedelta
from email.utils import getaddresses, parseaddr, parsedate_to_datetime
from html.parser import HTMLParser
from urllib.parse import urljoin, urlsplit
from zoneinfo import ZoneInfo

import httpx
import recurring_ical_events
from defusedxml import ElementTree
from icalendar import Calendar

DAV = "{DAV:}"
CAL = "{urn:ietf:params:xml:ns:caldav}"
BASE = "https://caldav.icloud.com/"


def identifier(*parts):
    return hashlib.sha256("\x00".join(map(str, parts)).encode()).hexdigest()


class TextBody(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts = []
        self.hidden = 0

    def handle_starttag(self, tag, attrs):
        if tag in {"script", "style", "head", "title"}:
            self.hidden += 1
        elif tag in {"p", "li", "div", "br", "tr", "h1", "h2"}:
            self.parts.append("\n")

    def handle_endtag(self, tag):
        if tag in {"script", "style", "head", "title"}:
            self.hidden = max(0, self.hidden - 1)

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def addresses(letter, field):
    return [a for _, a in getaddresses([str(s) for s in letter.get_all(field, [])]) if "@" in a]


def refs(value):
    return list(dict.fromkeys(re.findall(r"<([^<>\s]{1,995})>", str(value or ""))))


def message_id(letter):
    # Some imported mail has an empty or malformed Message-ID. Python 3.12's
    # header parser can raise IndexError even for "Message-ID: <>".
    try:
        header = str(letter.get("Message-ID", "")).strip()
    except IndexError:
        return None
    value = header[1:-1] if header.startswith("<") and header.endswith(">") else header
    return value if re.fullmatch(r"[^<>\s@]+@[^<>\s@]+", value) else None


def parse_message(raw):
    letter = email.message_from_bytes(raw, policy=email.policy.default)
    # A preview can end before the first nested boundary. get_body then
    # mistakes the first character of the related preamble for a MIME part.
    # Keep the container and its position, but never use the preamble as text.
    broken = False
    for part in letter.walk():
        if not part.is_multipart() and part.get_content_type() == "multipart/related":
            part.set_payload([])
            broken = True
    return letter, broken


def envelope_id(uid):
    return identifier("mail", uid)


def envelope(raw, uid, now, *, complete=True, body_limit=16000, reading=False):
    letter, broken = parse_message(raw)
    complete = complete and not broken
    part = letter.get_body(preferencelist=("plain", "html"))
    try:
        body = part.get_content(errors="replace") if part else ""
    except (LookupError, UnicodeError):
        body = ""
    html = part is not None and part.get_content_type() == "text/html"
    if html:
        parser = TextBody()
        parser.feed(body)
        parser.close()
        body = "\n".join(x.strip() for x in "".join(parser.parts).splitlines() if x.strip())
    try:
        when = parsedate_to_datetime(str(letter["Date"]))
        if when.tzinfo is None:
            when = when.replace(tzinfo=UTC)
    except (ValueError, TypeError, OverflowError):
        when = now
    sender = str(letter.get("From", ""))
    name, address = parseaddr(sender)
    _, reply = parseaddr(str(letter.get("Reply-To") or sender))
    meta = {"hasHTML": letter.get_body(preferencelist=("html",)) is not None}
    if reading and meta["hasHTML"]:
        from .mail_reading import blocks

        meta["mailBlocks"] = blocks(letter)
    return {
        "id": envelope_id(uid),
        "kind": "mail",
        "title": str(letter.get("Subject") or "No subject")[:300],
        "body": sender + "\n\n" + body.strip()[:body_limit],
        "date": when.astimezone(UTC).isoformat(),
        "source": "Mail",
        "meta": {
            **meta,
            "sender": sender,
            "to": addresses(letter, "To"),
            "cc": addresses(letter, "Cc"),
            "references": list(
                dict.fromkeys(refs(letter["References"]) + refs(letter["In-Reply-To"]))
            ),
            "files": [
                {
                    "part": i,
                    "name": p.get_filename() or p.get_content_type(),
                    "mime": p.get_content_type(),
                }
                for i, p in enumerate(letter.walk())
                if complete
                and not p.is_multipart()
                and (
                    p.get_filename()
                    or p.get_content_disposition() == "attachment"
                    or p.get_content_type() == "text/calendar"
                    or p.get_content_maintype() == "image"
                )
            ],
            "truncated": not complete
            or (body_limit is not None and len(body.strip()) > body_limit),
            "direct": not any(
                letter.get(k)
                for k in (
                    "Cc",
                    "List-Id",
                    "List-Unsubscribe",
                    "Auto-Submitted",
                    "Precedence",
                    "In-Reply-To",
                    "References",
                )
            )
            and len(getattr(letter["To"], "addresses", ())) == 1
            and not letter.is_multipart()
            and letter.get_content_type() == "text/plain",
            "name": name,
            "address": address,
            "recipient": reply,
            "messageID": message_id(letter),
            "plain": bool(part) and not html,
            "complete": bool(
                complete
                and not letter.defects
                and body.strip()
                and (body_limit is None or len(body.strip()) <= body_limit)
                and reply
                and "@" in reply
            ),
        },
    }


def url(base, href):
    if not href:
        raise ValueError("Missing CalDAV resource.")
    target = urljoin(base, href)
    parts = urlsplit(target)
    host = parts.hostname or ""
    if (
        parts.scheme != "https"
        or parts.port not in (None, 443)
        or parts.username
        or not (host == "icloud.com" or host.endswith(".icloud.com"))
    ):
        raise ValueError("Unexpected CalDAV location.")
    return target


def dav(client, method, target, content, depth):
    headers = {"Depth": str(depth), "Content-Type": "application/xml; charset=utf-8"}
    for _ in range(4):
        r = client.request(method, target, headers=headers, content=content.encode())
        if r.status_code in (301, 302, 307, 308):
            target = url(target, r.headers["location"])
            continue
        r.raise_for_status()
        return target, ElementTree.fromstring(r.content)
    raise RuntimeError("Too many calendar redirects.")


def find(client, target, tag):
    payload = f'<propfind xmlns="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><prop><{tag}/></prop></propfind>'
    target, root = dav(client, "PROPFIND", target, payload, 0)
    return url(
        target, root.findtext(f".//{tag.replace('c:', CAL) if ':' in tag else DAV + tag}/{DAV}href")
    )


def events(ics, calendar, start, end, zone):
    rows = []

    def local(dt):
        if not isinstance(dt, datetime):
            return dt.isoformat()
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=zone)
        return dt.astimezone(zone).isoformat()

    parsed = Calendar.from_ical(ics)
    recurring = {
        str(ev["uid"])
        for ev in parsed.walk("VEVENT")
        if any(k in ev for k in ("RRULE", "RDATE", "RECURRENCE-ID"))
    }
    for ev in recurring_ical_events.of(parsed).between(start, end):
        status = str(ev.get("status", "CONFIRMED")).lower()
        if status == "cancelled":
            continue
        at = local(ev.start)
        until = local(ev.end)
        original = ev.get("recurrence-id")
        slot = (
            local(original.dt) if str(ev["uid"]) in recurring and original is not None else "single"
        )
        identity = identifier("occurrence", calendar, str(ev["uid"]), slot)
        title = str(ev.get("summary", "Event"))
        if str(ev.get("X-BOK-CANCELLED", "")) == "TRUE" or (
            title.startswith("Cancelled · ") and str(ev.get("TRANSP", "")) == "TRANSPARENT"
        ):
            status = "cancelled"
        time = at[11:16] + " – " + until[11:16] if "T" in at else "All day"
        body = "\n".join(x for x in (time, str(ev.get("location", "")), status.capitalize()) if x)
        people = ev.get("attendee", [])
        if not isinstance(people, list):
            people = [people]
        contacts = [str(a)[7:] for a in people if str(a).lower().startswith("mailto:")][:50]
        rows.append(
            {
                "id": identifier(calendar, ev["uid"], at),
                "kind": "event",
                "title": title,
                "body": body,
                "date": at,
                "source": "Calendar",
                "meta": {
                    "occurrence": identity,
                    "uid": str(ev["uid"]),
                    "people": contacts,
                    "invitation": "ATTENDEE" in ev or "ORGANIZER" in ev,
                    "recurrence": slot if slot != "single" else None,
                    "location": str(ev.get("LOCATION", "")),
                    "notes": str(ev.get("DESCRIPTION", "")),
                    "end": until,
                    "status": status,
                },
            }
        )
    return rows


def checked_responses(root, element):
    if root.tag != DAV + "multistatus":
        raise ValueError("Unexpected calendar response.")
    for res in root.findall(DAV + "response"):
        statuses = list(res.iter(DAV + "status"))
        if not statuses or any(not re.match(r"^HTTP/\S+ 2\d\d", st.text or "") for st in statuses):
            raise ValueError("Calendar returned an incomplete response.")
        data = res.find(".//" + element)
        if data is None or (element == CAL + "calendar-data" and not (data.text or "").strip()):
            raise ValueError("Calendar response is missing data.")
        yield res


def agenda(config, start=None, end=None):
    zone = ZoneInfo(config.get("timezone", "UTC"))
    today = datetime.now(zone).date()
    start = start or today - timedelta(days=90)
    end = end or today + timedelta(days=366)
    if end <= start:
        raise ValueError("The end date must be after the start date.")
    first = datetime.combine(start, datetime.min.time(), zone)
    last = datetime.combine(end, datetime.min.time(), zone)
    with httpx.Client(auth=(config["apple_id"], config["app_password"]), timeout=40) as c:
        principal = find(c, BASE, "current-user-principal")
        home = find(c, principal, "c:calendar-home-set")
        home, root = dav(
            c, "PROPFIND", home, '<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>', 1
        )
        rows = []
        seen = False
        for res in checked_responses(root, DAV + "resourcetype"):
            if res.find(".//" + CAL + "calendar") is None:
                continue
            seen = True
            address = url(home, res.findtext(DAV + "href"))
            report = f"""<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
            <d:prop><d:getetag/><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR">
            <c:comp-filter name="VEVENT"><c:time-range start="{first.astimezone(UTC):%Y%m%dT%H%M%SZ}" end="{last.astimezone(UTC):%Y%m%dT%H%M%SZ}"/>
            </c:comp-filter></c:comp-filter></c:filter></c:calendar-query>"""
            _, data = dav(c, "REPORT", address, report, 1)
            for resource in checked_responses(data, CAL + "calendar-data"):
                content = resource.findtext(".//" + CAL + "calendar-data")
                items = events(content, address, first, last, zone)
                role = "other"
                for name, field in (
                    ("primary", "calendar_url"),
                    ("assistant", "assistant_calendar_url"),
                ):
                    if (config.get(field) or "").rstrip("/") == address.rstrip("/"):
                        role = name
                for item in items:
                    item["meta"]["role"] = role
                href = resource.findtext(DAV + "href")
                etag = resource.findtext(".//" + DAV + "getetag")
                if href and etag:
                    for item in items:
                        item["meta"].update(resource=url(address, href), etag=etag)
                rows.extend(items)
        if not seen:
            raise ValueError("No readable calendars returned.")
        return rows
