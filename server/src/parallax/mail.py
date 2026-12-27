"""Read-only IMAP and CalDAV import for one iCloud account."""

import email
import email.policy
import hashlib
import imaplib
import re
import ssl
from datetime import UTC, datetime, timedelta
from email.utils import parseaddr, parsedate_to_datetime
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


def envelope(raw, uid, now, *, complete=True):
    letter = email.message_from_bytes(raw, policy=email.policy.default)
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
    mid = str(letter.get("Message-ID", "")).strip().strip("<>")
    if not mid or any(c.isspace() or c in "<>" for c in mid):
        mid = None
    return {
        "id": identifier("mail", uid),
        "kind": "mail",
        "title": str(letter.get("Subject") or "No subject")[:300],
        "body": sender + "\n\n" + body.strip()[:16000],
        "date": when.astimezone(UTC).isoformat(),
        "source": "Mail",
        "meta": {
            "sender": sender,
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
            "messageID": mid,
            "plain": bool(part) and not html,
            "complete": bool(
                complete
                and not letter.defects
                and body.strip()
                and len(sender) + len(body) + 2 <= 12000
                and reply
                and "@" in reply
            ),
        },
    }


def inbox(config, limit=60):
    with imaplib.IMAP4_SSL(
        "imap.mail.me.com", 993, ssl_context=ssl.create_default_context(), timeout=30
    ) as box:
        box.login(config["apple_id"], config["app_password"])
        status, data = box.select("INBOX", readonly=True)
        if status != "OK":
            raise RuntimeError("Could not open inbox for reading.")
        count = int(data[0])
        if not count:
            return []
        validity = box.response("UIDVALIDITY")[1][0]
        status, messages = box.fetch(
            f"{max(1, count - limit + 1)}:{count}", "(UID RFC822.SIZE BODY.PEEK[]<0.262144>)"
        )
        if status != "OK":
            raise RuntimeError("Could not retrieve messages.")
        rows = []
        for msg in messages:
            if not isinstance(msg, tuple):
                continue
            info, raw = msg
            uid = info.split(b"UID ", 1)[1].split()[0].decode()
            size = re.search(rb"RFC822\.SIZE (\d+)", info, re.IGNORECASE)
            complete = size is not None and int(size[1]) == len(raw)
            rows.append(envelope(raw, f"{validity!r}/{uid}", datetime.now(UTC), complete=complete))
        return rows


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


def agenda(config):
    zone = ZoneInfo(config.get("timezone", "UTC"))
    today = datetime.now(zone).date()
    start = today - timedelta(days=90)
    end = today + timedelta(days=366)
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
            <d:prop><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR">
            <c:comp-filter name="VEVENT"><c:time-range start="{start:%Y%m%d}T000000Z" end="{end:%Y%m%d}T000000Z"/>
            </c:comp-filter></c:comp-filter></c:filter></c:calendar-query>"""
            _, data = dav(c, "REPORT", address, report, 1)
            for resource in checked_responses(data, CAL + "calendar-data"):
                content = resource.findtext(".//" + CAL + "calendar-data")
                rows.extend(events(content, address, start, end, zone))
        if not seen:
            raise ValueError("No readable calendars returned.")
        return rows
