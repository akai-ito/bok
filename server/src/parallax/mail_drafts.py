"""Read exact source messages and create reviewed IMAP drafts. No delivery operation."""

import base64
import hashlib
import io
import logging
import re
from email import policy
from email.message import EmailMessage
from email.utils import formatdate, getaddresses
from html import escape

from icalendar import Calendar
from PIL import Image, ImageOps
from pypdf import PdfReader

from .mail import addresses, identifier, message_id, parse_message, refs
from .mailbox import MailError, check_origin, folders, special


def original(client, cfg, item):
    uid = check_origin(client, cfg, item)
    return read(client, uid, item["meta"].get("messageID"))


class Oversized(MailError):
    pass


def raw_message(client, uid):
    # Do not trust RFC822.SIZE as either the download limit or proof of
    # completeness. Ask for one byte beyond the limit and check the literal.
    limit = 30 * 1024 * 1024
    result = client.fetch([uid], [f"BODY.PEEK[]<0.{limit + 1}>"]).get(uid, {})
    data = result.get(b"BODY[]", result.get(b"BODY[]<0>"))
    if not data:
        raise MailError("The mail server returned no message.")
    if len(data) > limit:
        raise Oversized("This message exceeds the 30 MB download limit.")
    return data


def read(client, uid, mid):
    letter, _ = parse_message(raw_message(client, uid))
    if mid and message_id(letter) != mid:
        raise MailError("The exact message could not be verified.")
    return letter


def parts(letter):
    return {
        i: p
        for i, p in enumerate(letter.walk())
        if not p.is_multipart()
        and (
            p.get_filename()
            or p.get_content_disposition() == "attachment"
            or p.get_content_type() == "text/calendar"
            or p.get_content_maintype() == "image"
        )
    }


def attachment(part):
    mime = part.get_content_type()
    raw = part.get_payload(decode=True)
    result = {"name": part.get_filename() or mime, "mime": mime, "bytes": len(raw)}
    if mime == "application/pdf":
        logging.getLogger("pypdf").setLevel(logging.ERROR)
        pdf = PdfReader(io.BytesIO(raw))
        if pdf.is_encrypted or len(pdf.pages) > 80:
            raise MailError("Encrypted PDFs and PDFs over 80 pages cannot be previewed.")
        text = "\n\n".join(page.extract_text() for page in pdf.pages)
        if not text.strip():
            raise MailError("This PDF contains no readable text.")
        result.update(text=text[:80000], truncated=len(text) > 80000)
    elif mime.startswith("image/"):
        with Image.open(io.BytesIO(raw)) as image:
            if image.width * image.height > 25_000_000:
                raise MailError("This image is too large to preview.")
            image.thumbnail((1600, 1600))
            buffer = io.BytesIO()
            ImageOps.exif_transpose(image).convert("RGB").save(buffer, "JPEG", quality=85)
            result["image"] = base64.b64encode(buffer.getvalue()).decode()
    elif mime == "text/calendar" or result["name"].lower().endswith(".ics"):
        calendar = Calendar.from_ical(raw)
        result["text"] = "\n".join(
            [str(calendar.get("METHOD", ""))]
            + [
                f"{key}  {value.to_ical().decode()}"
                for event in calendar.walk("VEVENT")
                for key, value in event.property_items()
                if key
                in {
                    "UID",
                    "SUMMARY",
                    "DTSTART",
                    "DTEND",
                    "LOCATION",
                    "DESCRIPTION",
                    "STATUS",
                    "ORGANIZER",
                    "ATTENDEE",
                    "RRULE",
                    "RECURRENCE-ID",
                    "SEQUENCE",
                }
            ]
        )
    elif mime.startswith("text/") and mime != "text/html":
        result.update(text=part.get_content()[:80000], truncated=len(part.get_content()) > 80000)
    return result


def recipients(cfg, letter, all_recipients):
    own = [cfg["address"], *cfg.get("aliases", [])]
    account = {a.casefold(): a for a in own}
    to, cc = addresses(letter, "To"), addresses(letter, "Cc")
    identity = next((account[a.casefold()] for a in to + cc if a.casefold() in account), own[0])
    seen = set(account)

    def unique(header):
        result = []
        for field in letter.get_all(header, []):
            if field.defects:
                raise MailError("Check the original message. A recipient is malformed.")
            for person in field.addresses:
                address = person.addr_spec.casefold()
                if not person.domain or not person.username:
                    raise MailError("A recipient does not have a complete address.")
                if address not in seen:
                    result.append(str(person))
                    seen.add(address)
        return result

    sent_as = next(
        (account[a.casefold()] for a in addresses(letter, "From") if a.casefold() in account), None
    )
    if sent_as:
        identity = sent_as
        targets = unique("To")
    else:
        targets = unique("Reply-To" if letter["Reply-To"] else "From")
    if all_recipients:
        targets += unique("To")
    copies = unique("Cc") if all_recipients else []
    if not targets:
        raise MailError("This reply has no external recipient.")
    return identity, targets, copies


def new_message(cfg, draft, sender, to, cc, subject, *, quote=""):
    allowed = {a.casefold(): a for a in (cfg["address"], *cfg.get("aliases", []))}
    if sender.casefold() not in allowed:
        raise MailError("Choose a configured sender or alias.")
    sender = allowed[sender.casefold()]
    msg = EmailMessage(policy=policy.SMTP)
    msg["From"] = sender
    msg["To"] = ", ".join(to)
    if cc:
        msg["Cc"] = ", ".join(cc)
    for name in ("To", "Cc"):
        if name == "Cc" and not cc:
            continue
        field = msg[name]
        if (
            not field.addresses
            or field.defects
            or any(not p.username or not p.domain for p in field.addresses)
        ):
            raise MailError("Specify complete recipient addresses.")
    msg["Subject"] = subject
    msg["Message-ID"] = "<" + identifier("bok-draft", cfg["key"], draft["id"]) + "@bok.invalid>"
    msg["Date"] = formatdate(localtime=True)
    signature = cfg.get("signatures", {}).get(sender, "")
    text = draft["body"].strip()
    suffix = "\n\n" + signature if signature and not text.endswith(signature) else ""
    suffix += quote
    msg.set_content(text + suffix)
    if html := draft.get("html"):
        literal = escape(suffix).replace("\r\n", "\n").replace("\n", "<br>")
        msg.add_alternative("<html><body>" + html + literal + "</body></html>", subtype="html")
    return msg


def compose(cfg, letter, draft, reply_all, selected, *, sender=None):
    parent = message_id(letter)
    if not parent:
        raise MailError("A threaded reply needs a valid Message-ID.")
    identity, to, cc = recipients(cfg, letter, reply_all)
    subject = str(letter.get("Subject", ""))
    subject = subject if re.match(r"(?i)^re\s*:", subject) else "Re: " + subject
    body = letter.get_body(preferencelist=("plain",))
    quote = ""
    if body:
        quote = f"\n\nOn {letter.get('Date', '')}, {letter['From']} wrote:\n"
        quote += "\n".join("> " + line for line in body.get_content().splitlines())
    msg = new_message(cfg, draft, sender or identity, to, cc, subject, quote=quote)
    msg["In-Reply-To"] = "<" + parent + ">"
    chain = refs(letter["References"]) or refs(letter["In-Reply-To"])
    msg["References"] = " ".join("<" + x + ">" for x in dict.fromkeys(chain + [parent]))
    available = parts(letter)
    for number in dict.fromkeys(selected):
        if number not in available:
            raise MailError("The selected file is no longer available.")
        part = available[number]
        msg.add_attachment(
            part.get_payload(decode=True),
            maintype=part.get_content_maintype(),
            subtype=part.get_content_subtype(),
            filename=part.get_filename() or "attachment",
        )
    return msg


def fingerprint(msg):
    # Mail providers can re-encode MIME and wrap headers. Compare what will actually be sent.
    html = msg.get_body(preferencelist=("html",))
    return (
        tuple(getaddresses([str(msg.get(k, ""))]) for k in ("From", "To", "Cc", "Bcc")),
        str(msg["Subject"]),
        refs(msg["In-Reply-To"]),
        refs(msg["References"]),
        msg.get_body(preferencelist=("plain",)).get_content().replace("\r\n", "\n").rstrip("\n"),
        html.get_content().replace("\r\n", "\n").rstrip("\n") if html else None,
        [
            (
                p.get_filename(),
                p.get_content_type(),
                hashlib.sha256(p.get_payload(decode=True)).digest(),
            )
            for p in msg.iter_attachments()
        ],
    )


def save_verified(client, cfg, msg):
    if cfg.get("allow_changes") is not True:
        raise MailError("Mailbox changes are disabled for this account.")
    if len(msg.as_bytes()) > 30 * 1024 * 1024:
        raise MailError("The complete draft exceeds 30 MiB.")
    folder = special(cfg, folders(client), "drafts")
    mid = str(msg["Message-ID"])

    def locate():
        client.select_folder(folder, readonly=True)
        found = []
        for uid in client.search(["HEADER", "Message-ID", mid]):
            candidate = read(client, uid, None)
            if message_id(candidate) == mid.strip("<>"):
                found.append(candidate)
        if len(found) > 1:
            raise MailError("More than one copy exists. Review Drafts in Mail.")
        return found[0] if found else None

    existing = locate()
    if existing is None:
        client.append(folder, msg.as_bytes(), flags=[b"\\Draft"])
        existing = locate()
    if existing is None or fingerprint(existing) != fingerprint(msg):
        raise MailError("Draft could not be verified. Check the original account before retrying.")
    return {"saved": True, "folder": folder}
