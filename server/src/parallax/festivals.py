"""Festival editions, programme selections and entries have different calendars."""

from datetime import UTC, date, datetime

from .screen_research import Evidence, objects, text

CATEGORY = "festival"

GUIDE = """
Return {"festival":{...}}. Use the organiser, official programme, box office and
entry platform when relevant. The audience comes first. Adapt to the type:
music or comedy sets, talks at a literary festival, chefs and tastings, art
installations, film screenings. Show the variety and the practical experience
of choosing among them. Do not invent a competition or submission process.
Identify the festival, avoid similarly named events, keep a local
edition separate from its parent. Respect a requested edition, otherwise lead with
the next confirmed edition. For a festival across cities focus on one edition.
Fields inside festival:
name (festival title without year), place (city and country), publisher, url (primary
festival page), about (40–65 words on the experience of going, the curatorial character
and one distinctive, tangible detail), edition (object), programme (object), entries
(object), followUps (two questions), gaps (array of brief specific uncertainties).
edition: {year (integer), start, end (ISO YYYY-MM-DD, only confirmed dates), venue,
url (evidence of dates), visit (one or two useful sentences about attending e.g.
location, passes or prices for that edition only), visitUrl, tickets (verified current
audience ticket page for this edition only, never entry platform or old tickets)}.
programme: find the newest published programme, even if a PREVIOUS edition.
{year (integer of FESTIVAL edition, not film production year), url (direct programme,
line-up or archive), label (e.g. Programme, Award winners or Official selection),
picks: [{title, credit (director or artist), duration, about (20–45 words with a vivid
specific premise, not a review), screening (short local day, time and venue ONLY if
this edition scheduled this work), url (evidence this work belonged to this edition),
detailUrl (illustrated page about THIS work, prefer an individual festival listing
or filmmaker page with still and synopsis), trailer (official trailer page)}]}.
Make a real effort to find 3–4 contrasting named works. Follow programme links,
printed schedules or past award lists. No invented screenings for winners. One year
per programme. Do not confuse other festivals or city editions. A title and credit
alone can be worthwhile. For non-film festivals use acts or performances instead.
entries: ONLY for festivals with a public call for entries. {year (event year, integer), url (official call or FilmFreeway), eligibility
(key categories, length cutoffs, premiere or production restrictions as verified),
deadlines:[{date (ISO YYYY-MM-DD), label (round), fee (standard fee and currency
with category e.g. shorts, for THIS round only)}], note (useful selection, format
or notification detail)}. Prefer the next and final deadlines over listing every
round. Confirm the exact fees, avoid member discounts. Never claim entries are open
from a listing alone. Do not blend years. Skip absent fields. Limit research to
roughly 10 targeted searches or opens, batch related lookups, finish promptly.
"""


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
