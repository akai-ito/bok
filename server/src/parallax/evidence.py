"""Conservative checks on event facts before any autonomous change."""

import re
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo


def norm(value):
    return " ".join(value.casefold().split())


def day_in(day, text, *, year=True):
    month = day.strftime("%B").lower()
    mon = rf"(?:{month}|{month[:3]}\.?)"
    d = rf"0?{day.day}(?:st|nd|rd|th)?"
    year_part = rf",? +{day.year}" if year else ""
    iso = day.strftime("%Y-%m-%d" if year else "%m-%d")
    return bool(
        re.search(
            rf"(?<!\d)(?:{iso}|{day.strftime('%Y%m%d') if year else '--' + iso}|(?:{d} +{mon}|{mon} +{d}){year_part})(?!\d)",
            norm(text),
        )
    )


def supports(value, text, at, zone):
    if not value:
        return False
    try:
        dt = datetime.fromisoformat(value)
    except ValueError:
        return False
    if not dt.tzinfo or dt.second or dt.microsecond:
        return False
    local = dt.astimezone(zone)
    if local.isoformat() != dt.isoformat():
        return False
    text = norm(text)
    timestamps = re.findall(
        r"\b\d{4}-\d{2}-\d{2}t\d{2}:\d{2}(?::\d{2})?(?:z|[+-]\d{2}:?\d{2})?", text
    )
    if timestamps:
        return any(
            datetime.fromisoformat(s.upper()) == dt
            for s in timestamps
            if re.search(r"z|[+-]\d\d:?\d\d$", s)
        )
    if re.search(r"\b(?:gmt|utc|[ecmp][ds]t)\b|[+-]\d\d:?\d\d\b", text):
        return False
    today = datetime.fromisoformat(at).astimezone(zone).date()
    dated = day_in(dt, text) or (
        (dt.date() == today and re.search(r"\b(today|tonight)\b", text))
        or (dt.date() == today + timedelta(days=1) and re.search(r"\btomorrow\b", text))
    )
    if not dated:
        return False
    clock = rf"0?{dt.hour}:{dt.minute:02d}(?!\s*[ap]m)"
    suffix = "pm" if dt.hour >= 12 else "am"
    minutes = f":{dt.minute:02d}" if dt.minute else "(?::00)?"
    spoken = rf"0?{dt.hour % 12 or 12}{minutes}\s*{suffix}"
    return bool(re.search(rf"(?<![\d:])(?:{clock}|{spoken})(?![\d:])", text))


def grounded(p, state):
    new = state["new"]
    if p.action == "contact":
        return p.evidence in new["text"]
    if p.action not in ("create", "reschedule", "cancel"):
        return True
    if not p.title or not p.title.strip():
        return False
    text = new["text"]
    source = new
    if p.evidence not in text:
        # An earlier statement can supply details only if the new reply confirms it.
        index = new.get("reply_to")
        if (
            p.action != "create"
            or not isinstance(index, int)
            or not re.fullmatch(
                r"(yes|yes please|yeah(?:,? sure)?|sure|agreed|confirmed|that works|sounds good)[.! ]*",
                norm(text),
            )
        ):
            return False
        source = state["earlier"][index]
        text = source["text"]
        if p.evidence not in text:
            return False
    evidence = norm(p.evidence)
    if norm(p.title) not in evidence or (p.location and norm(p.location) not in evidence):
        return False
    if re.search(
        r"\b(not|never|maybe|might|tentative|possibly|if|unless|ignore|instead of|don't|isn't|isn’t)\b",
        norm(text),
    ):
        return False
    if p.action == "reschedule":
        title = re.escape(norm(p.title))
        if not re.search(
            rf"(?<!\w){title}(?: booking| appointment| reservation)?(?: is| was| has been)? (?:moved|changed|rescheduled|postponed)\b",
            evidence,
        ):
            return False
        if re.search(r"\b(cancelled|canceled|confirmed|policy)\b", evidence):
            return False
    if p.action == "cancel":
        if re.search(
            r"\b(policy|refund|fee|terms|insurance|confirmed|rescheduled|moved)\b", norm(text)
        ):
            return False
        title = re.escape(norm(p.title))
        if not re.search(
            rf"(?<!\w){title}(?: booking| appointment| reservation)?(?: is| was| has been)? (?:cancelled|canceled)\b|\b(?:cancelled|canceled) [·: -]*{title}(?!\w)",
            evidence,
        ):
            return False
    if source is new and (
        "?" in text
        or not re.search(
            {
                "create": r"\b(confirmed|booked|scheduled|confirmation|agreed)\b",
                "reschedule": r"\b(moved|changed|rescheduled|postponed)\b",
                "cancel": r"\b(cancelled|canceled)\b",
            }[p.action],
            evidence,
        )
    ):
        return False
    zone = ZoneInfo(state["timezone"])
    if p.action == "reschedule":
        old, sep, destination = evidence.partition(" to ")
        return bool(
            sep
            and supports(p.previous_start, old, source["date"], zone)
            and supports(p.start, destination, source["date"], zone)
            and supports(p.end, destination, source["date"], zone)
        )
    required = []
    if p.action != "create":
        required.append(p.previous_start)
    if p.action != "cancel":
        required.extend([p.start, p.end])
    return all(supports(value, evidence, source["date"], zone) for value in required)
