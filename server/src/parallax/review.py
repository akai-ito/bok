"""Conservative review rules. No models read the mailbox in this worker."""

import json
import re
from collections import Counter
from datetime import UTC, datetime, timedelta

from .mail import identifier
from .store import stamp

_ACK = re.compile(
    r"(?:please |(?:can|could|would) you (?:please )?)"
    r"(?:confirm|acknowledge) (?:receipt(?: of (?:this|the) (?:email|message))?|"
    r"(?:that )?you(?: have|['’]ve)? received (?:this|the) (?:email|message))[.?!]?",
    re.IGNORECASE,
)


def eligible_ack(item):
    meta = item["meta"]
    if not meta.get("complete") or not meta.get("direct") or not meta.get("messageID"):
        return False
    if re.search(
        r"no[._-]?reply|notification|automated|mailer-daemon|unsubscribe",
        meta["recipient"],
        re.IGNORECASE,
    ):
        return False
    if meta["address"].casefold() != meta["recipient"].casefold():
        return False
    _, _, text = item["body"].partition("\n\n")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if lines and re.fullmatch(r"(?:Hello|Hi|Dear)(?: [\w.-]{1,25})?[,!]?", lines[0], re.IGNORECASE):
        lines.pop(0)
    if len(lines) > 1 and re.fullmatch(
        r"(?:thanks|thank you|regards)[.,!]?", lines[-1], re.IGNORECASE
    ):
        lines.pop()
    return bool(len(lines) == 1 and _ACK.fullmatch(lines[0]))


def prepare(db, letters):
    setting = db.execute("SELECT value FROM preferences WHERE key='receipts'").fetchone()
    if not setting:
        return
    since = max(datetime.fromisoformat(setting[0]), datetime.now(UTC) - timedelta(days=1))
    for letter in letters:
        if not eligible_ack(letter):
            continue
        received = datetime.fromisoformat(letter["date"])
        if not since <= received <= datetime.now(UTC):
            continue
        meta = letter["meta"]
        key = identifier("receipt", meta.get("account", ""), meta["messageID"])
        if not db.execute("INSERT OR IGNORE INTO handled VALUES(?,?)", (key, stamp())).rowcount:
            continue
        if db.execute(
            "SELECT 1 FROM records WHERE kind IN ('queued','draft') AND json_extract(meta,'$.origin')=?",
            (letter["id"],),
        ).fetchone():
            continue
        fields = {k: meta[k] for k in ("address", "recipient", "messageID", "name")}
        fields.update(
            provider=meta.get("provider"),
            origin=letter["id"],
            reason="Only a confirmation of receipt was requested.",
            **{"from": "Mail"},
        )
        title = letter["title"]
        if not title.lower().startswith("re:"):
            title = "Re: " + title
        db.execute(
            "INSERT INTO records VALUES(?,?,?,?,?,?,?)",
            (
                key,
                "draft",
                title[:180],
                "Thanks, I’ve received your email.",
                stamp(),
                "Draft",
                json.dumps(fields),
            ),
        )


def occurrence(item):
    return item["meta"].get("occurrence")


def describe(value):
    dt = datetime.fromisoformat(value)
    return dt.strftime("%a %d %b, %H:%M" if "T" in value else "%a %d %b")


def changes(before, after):
    old = {occurrence(x): x for x in before}
    old_count = Counter(map(occurrence, before))
    new_count = Counter(map(occurrence, after))
    for event in after:
        key = occurrence(event)
        if not key or old_count[key] != 1 or new_count[key] != 1:
            continue
        prior = old[key]
        meta = event["meta"]
        was = prior["meta"]
        summary = []
        if prior["date"] != event["date"]:
            summary.append(f"Moved from {describe(prior['date'])} to {describe(event['date'])}.")
        if was.get("status") != meta.get("status") and meta.get("status") in (
            "tentative",
            "confirmed",
        ):
            summary.append(f"Now {meta['status']}.")
        if summary:
            meta["change"] = " ".join(summary)
            meta["changed"] = stamp()
        elif (
            was.get("change")
            and was.get("changed")
            and datetime.fromisoformat(was["changed"]) > datetime.now(UTC) - timedelta(days=7)
        ):
            meta.update(change=was["change"], changed=was["changed"])
