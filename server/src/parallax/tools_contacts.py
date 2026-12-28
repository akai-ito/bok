"""Field edits to live vCards. Unrelated properties, groups and extensions survive."""

import base64
import io
import re
import uuid
from datetime import UTC, date, datetime
from xml.sax.saxutils import escape

from PIL import Image, ImageOps

from . import mail, organize, tools_files
from .mailbox import MailError

CARD = "{urn:ietf:params:xml:ns:carddav}"
FIELDS = {
    "name": "FN",
    "structured_name": "N",
    "nickname": "NICKNAME",
    "phone": "TEL",
    "email": "EMAIL",
    "birthday": "BDAY",
    "address": "ADR",
    "company": "ORG",
    "job": "TITLE",
    "website": "URL",
    "note": "NOTE",
    "department": "X-DEPARTMENT",
    "social": "X-SOCIALPROFILE",
    "photo": "PHOTO",
    "related": "X-ABRELATEDNAMES",
    "anniversary": "X-ABDATE",
    "pronouns": "X-PRONOUNS",
    "phonetic_first": "X-PHONETIC-FIRST-NAME",
    "phonetic_last": "X-PHONETIC-LAST-NAME",
    "instant_message": "IMPP",
    "role": "ROLE",
    "timezone": "TZ",
}
NAMES = {v: k for k, v in FIELDS.items()}
SINGLE = {"FN", "N", "NICKNAME", "BDAY", "PHOTO", "TITLE", "NOTE", "ROLE", "TZ"}


def parse(raw):
    lines = re.sub(r"\r?\n[ \t]", "", raw.decode("utf-8")).splitlines()
    if (
        not lines
        or lines[0] != "BEGIN:VCARD"
        or lines[-1] != "END:VCARD"
        or lines.count("BEGIN:VCARD") != 1
    ):
        raise MailError("Invalid contact card.")
    return lines


def key(line):
    return line.partition(":")[0].split(";")[0].split(".")[-1].upper()


def value(line):
    head, _, raw = line.partition(":")
    if key(line) == "PHOTO":
        return "photo"
    if key(line) == "BDAY" and "X-APPLE-OMIT-YEAR=1604" in head.upper() and raw.startswith("1604-"):
        return "-" + raw[4:]
    return re.sub(r"\\(.)", lambda m: "\n" if m[1] in ("n", "N") else m[1], raw)


def card_row(raw, target, etag):
    fields = []
    uid = title = rev = ""
    for line in parse(raw):
        k = key(line)
        if k == "UID":
            uid = value(line)
        elif k == "REV":
            stamp = datetime.fromisoformat(value(line))
            rev = (stamp.astimezone(UTC) if stamp.tzinfo else stamp).isoformat()
        if k == "FN":
            title = value(line)
        if k in NAMES or k.startswith("X-"):
            fields.append(
                {"field": NAMES.get(k, k), "value": value(line), "property": line.partition(":")[0]}
            )
    if not uid:
        raise MailError("Contact has no stable identifier.")
    return {
        "id": mail.identifier("contact", target, uid, etag),
        "title": title or "Contact",
        "date": rev,
        "source": "iCloud Contacts",
        "kind": "contact",
        "body": "\n".join(x["field"] + " · " + x["value"] for x in fields if x["field"] != "name"),
        "meta": {"uid": uid, "resource": target, "etag": etag, "fields": fields},
    }


def contacts(cfg, query):
    parent = organize.base(cfg, "addressbook_url")
    # Ask only for searchable fields. Photos are fetched by the exact card id.
    props = "".join(
        f'<c:prop name="{k}"/>'
        for k in (
            "UID",
            "REV",
            "FN",
            "N",
            "NICKNAME",
            "TEL",
            "EMAIL",
            "ORG",
            "TITLE",
            "ADR",
            "BDAY",
            "URL",
        )
    )
    match = (
        "".join(
            f'<c:prop-filter name="{k}"><c:text-match collation="i;unicode-casemap" match-type="contains">{escape(query)}</c:text-match></c:prop-filter>'
            for k in ("FN", "N", "EMAIL", "TEL", "NICKNAME", "ORG", "ADR", "TITLE", "URL", "NOTE")
        )
        if query
        else '<c:prop-filter name="FN"/>'
    )
    report = f"""<c:addressbook-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">
    <d:prop><d:getetag/><c:address-data>{props}</c:address-data></d:prop>
    <c:filter test="anyof">{match}</c:filter></c:addressbook-query>"""
    with organize.session(cfg) as client:
        parent, root = mail.dav(client, "REPORT", parent, report, 1)
        for res in mail.checked_responses(root, CARD + "address-data"):
            raw = res.findtext(".//" + CARD + "address-data").encode()
            etag = res.findtext(".//" + mail.DAV + "getetag")
            target = organize.resource(parent, res.findtext(mail.DAV + "href"))
            yield card_row(raw, target, etag)


def read_card(home, client, cfg, ref, photo=False):
    target, raw, _ = organize.existing(client, organize.base(cfg, "addressbook_url"), ref)
    item = card_row(raw, target, ref["meta"]["etag"])
    if item["meta"]["uid"] != ref["meta"]["uid"]:
        raise MailError("This contact changed. Search again.")
    if photo:
        for line in parse(raw):
            if key(line) == "PHOTO" and "ENCODING=B" in line.partition(":")[0].upper():
                data = base64.b64decode(line.partition(":")[2], validate=True)
                with Image.open(io.BytesIO(data)) as image:
                    mime = Image.MIME.get(image.format, "application/octet-stream")
                return tools_files.export(home, data, "photo", mime)
        raise MailError("No embedded photo on this card.")
    return item


def photo_value(home, path):
    raw = tools_files.load(home, path, 12 * 1024 * 1024)
    with Image.open(io.BytesIO(raw)) as source:
        if source.width * source.height > 25_000_000:
            raise MailError("This photo is too large.")
        source.thumbnail((1200, 1200))
        buf = io.BytesIO()
        ImageOps.exif_transpose(source).convert("RGB").save(buf, "JPEG", quality=88)
        return base64.b64encode(buf.getvalue()).decode()


def folded(line):
    # A vCard continuation begins with a space and counts toward the 75-octet limit.
    if line.isascii():
        return "\r\n ".join(line[i : i + 74] for i in range(0, len(line), 74))
    result = ""
    size = 0
    for c in line:
        if size + len(c.encode()) > 74:
            result += "\r\n "
            size = 0
        result += c
        size += len(c.encode())
    return result


def edit(home, lines, change):
    name = change["field"]
    k = FIELDS.get(name, name.upper())
    if k not in NAMES and not re.fullmatch("X-[A-Z0-9-]+", k):
        raise MailError("Choose a supported vCard field.")
    data = change["value"]
    previous = change.get("previous")
    label = change.get("label")
    matches = [
        i
        for i, line in enumerate(lines)
        if key(line) == k and (previous is None or value(line) == previous)
    ]
    if previous is not None and len(matches) != 1:
        raise MailError("This value is missing or ambiguous. Check the current contact.")
    replace = previous is not None or k in SINGLE
    if replace and len(matches) > 1:
        raise MailError("Choose an exact previous value.")
    old = matches[0] if matches and replace else None
    if data == "":
        if old is None or k in ("FN", "N"):
            raise MailError("Select an existing removable field.")
        lines.pop(old)
        return
    if old is None and any(value(lines[i]) == data for i in matches):
        return
    head = lines[old].partition(":")[0] if old is not None else k
    if label:
        if not re.fullmatch(r"[a-zA-Z0-9-]+", label):
            raise MailError("Use a vCard type such as home, work or cell.")
        head = re.sub("(?i);TYPE=[^;]*", "", head) + ";TYPE=" + label.upper()
    if k == "BDAY":
        head = k
        if data.startswith("--"):
            head += ";X-APPLE-OMIT-YEAR=1604"
            data = "1604" + data[1:]
        if date.fromisoformat(data).isoformat() != data:
            raise MailError("Use YYYY-MM-DD or --MM-DD for birthdays.")
    elif k == "PHOTO":
        head = "PHOTO;ENCODING=b;TYPE=JPEG"
        data = photo_value(home, data)
    else:
        data = (
            data.replace("\\", "\\\\")
            .replace("\r\n", "\n")
            .replace("\r", "\n")
            .replace("\n", "\\n")
            .replace(",", "\\,")
        )
        if k not in {"N", "ADR", "ORG"}:
            data = data.replace(";", "\\;")
        elif k == "ADR" and ";" not in data:
            data = ";;" + data + ";;;;"
        elif k == "N" and data.count(";") != 4:
            raise MailError("Use family;given;additional;prefix;suffix for structured_name.")
    if old is None:
        lines.insert(-1, head + ":" + data)
    else:
        lines[old] = head + ":" + data


def contact_edit(home, client, cfg, action, ref=None, changes=()):
    if cfg.get("auto_contacts") is not True:
        raise MailError("Contact changes are disabled.")
    parent = organize.base(cfg, "addressbook_url")
    if action == "create":
        if ref:
            raise MailError("Create a new contact without an existing id.")
        uid = str(uuid.uuid4())
        target = parent + uid + ".vcf"
        guard = {"If-None-Match": "*"}
        lines = ["BEGIN:VCARD", "VERSION:3.0", "UID:" + uid, "END:VCARD"]
    else:
        if not ref or ref["kind"] != "contact":
            raise MailError("Use a contact result id.")
        target, raw, guard = organize.existing(client, parent, ref)
        lines = parse(raw)
        uid = ref["meta"]["uid"]
        if [value(x) for x in lines if key(x) == "UID"] != [uid]:
            raise MailError("This contact changed. Search again.")
        if action == "delete":
            if changes:
                raise MailError("Delete the whole card without field edits.")
            organize.write(client, target, guard, None, "text/vcard")
            return {"deleted": True}
    if "VERSION:3.0" not in lines or not changes:
        raise MailError("Editing requires field changes to a vCard 3.0 contact.")
    for change in changes:
        edit(home, lines, change)
    title = next((value(x) for x in lines if key(x) == "FN"), None)
    if not title:
        raise MailError("Specify a name for this contact.")
    if not any(key(x) == "N" for x in lines):
        edit(
            home,
            lines,
            {"field": "structured_name", "value": ";" + title.replace(";", " ") + ";;;"},
        )
    content = ("\r\n".join(folded(line) for line in lines) + "\r\n").encode()
    saved = organize.write(client, target, guard, content, "text/vcard")
    check = parse(saved.content)
    if any(c["field"] == "photo" for c in changes):

        def photos(card):
            return [line.partition(":")[2] for line in card if key(line) == "PHOTO"]

        if photos(check) != photos(lines):
            raise MailError(
                "The provider returned a different photo. Inspect the saved contact before retrying."
            )
    for k in {"UID", *(FIELDS.get(c["field"], c["field"].upper()) for c in changes)}:
        if sorted(value(x) for x in check if key(x) == k) != sorted(
            value(x) for x in lines if key(x) == k
        ):
            raise MailError("The saved contact differs. Check Contacts before retrying.")
    return {"saved": True, "name": title}
