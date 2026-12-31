"""Festival editions, programme selections and entries have different calendars."""

from datetime import UTC, date, datetime

from .screen_research import Evidence, objects, text

CATEGORY = "festival"


def year(value):
    try:
        number = int(str(value))
        if 1900 <= number <= 2200:
            return number
    except ValueError:
        pass
    return None


def day(value):
    if isinstance(value, str):
        try:
            return date.fromisoformat(value).isoformat()
        except ValueError:
            pass
    return None


def edition(raw, evidence):
    if not isinstance(raw, dict) or not (y := year(raw.get("year"))):
        return None
    url = evidence.cite(raw.get("url"), f"{y} dates and venue", "Festival dates")
    if not url:
        return None
    start, end = day(raw.get("start")), day(raw.get("end"))
    if start and int(start[:4]) != y:
        start = end = None
        evidence.gaps.append("Conflicting festival dates")
    if end and (not start or end < start or int(end[:4]) > y + 1):
        end = None
    visit = text(raw.get("visit"), 650)
    if not evidence.cite(raw.get("visitUrl"), f"Visiting in {y}", "Visitor information"):
        visit = ""
    tickets = None
    if start and (end or start) >= datetime.now(UTC).date().isoformat():
        tickets = evidence.cite(raw.get("tickets"), f"{y} audience tickets", "Audience tickets")
    return {
        "year": y,
        "url": url,
        "start": start,
        "end": end,
        "venue": text(raw.get("venue")),
        "visit": visit,
        "tickets": tickets,
    }


def programme(raw, evidence):
    if not isinstance(raw, dict) or not (y := year(raw.get("year"))):
        return None
    label = text(raw.get("label"), 65) or "Programme"
    page = evidence.cite(raw.get("url"), f"{y} {label}", "Programme for " + str(y))
    if not page:
        return None
    picks = []
    seen = set()
    for p in objects(raw.get("picks")):
        name = text(p.get("title"), 150)
        if not name or name.casefold() in seen:
            continue
        url = evidence.cite(p.get("url"), f"{name} · {y}", "Selection · " + name)
        if not url:
            continue
        detail = evidence.cite(p.get("detailUrl"), name)
        about = text(p.get("about"), 720) if detail or not p.get("detailUrl") else ""
        seen.add(name.casefold())
        picks.append(
            {
                "title": name,
                "credit": text(p.get("credit")),
                "duration": text(p.get("duration"), 75),
                "url": url,
                "detailUrl": detail,
                "about": about,
                "screening": text(p.get("screening")),
                "trailer": evidence.cite(p.get("trailer"), "Trailer · " + name),
            }
        )
        if len(picks) == 5:
            break
    return {"year": y, "label": label, "url": page, "picks": picks}


def entries(raw, evidence):
    if not isinstance(raw, dict) or not (y := year(raw.get("year"))):
        return None
    url = evidence.cite(raw.get("url"), f"{y} entry rules and fees", "Entry rules")
    if not url:
        return None
    deadlines = []
    for item in objects(raw.get("deadlines")):
        when = day(item.get("date"))
        if when and y - 1 <= int(when[:4]) <= y:
            deadlines.append(
                {
                    "date": when,
                    "label": text(item.get("label")) or "Deadline",
                    "fee": text(item.get("fee"), 310),
                }
            )
    return {
        "year": y,
        "url": url,
        "eligibility": text(raw.get("eligibility"), 1100),
        "note": text(raw.get("note"), 700),
        "deadlines": sorted(deadlines, key=lambda r: r["date"])[:8],
    }


def article(data, links):
    evidence = Evidence(links)
    fields = {
        "place": text(data.get("place")),
        "edition": edition(data.get("edition"), evidence),
        "programme": programme(data.get("programme"), evidence),
        "entries": entries(data.get("entries"), evidence),
    }
    return evidence.article(CATEGORY, data, fields)
