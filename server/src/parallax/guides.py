"""Research a public event, recurring activity, venue, class, service or essay."""

import asyncio
import json
import re
from datetime import UTC, date, datetime

from parallax import discovery_art as art
from parallax import screen_research
from parallax.models import codex
from parallax.screen_research import Evidence, objects, text

FORMAT = """
Research as of the supplied date. Write in plain British English. Keep the requested
subject, edition, branch or session fixed. Prior links are leads to recheck. Do not
reuse expired listings as upcoming ones. Never assume the reader is booked. Prefer
the organiser or creator and find specific useful pages beyond the homepage. Seek
excellent photos of the experience, the interior, works or route. Open the exact
illustrated pages. Do not supply invented media, opening times, prices or map pins.
Use about 8–14 efficient searches with batched opens. Return an object under the
one named category with these fields:
name (public title, concise; keep dates out of the name), publisher, url (the precise
official page), label (a useful identifying line, e.g. neighbourhood or distance,
under 75 chars), about (one natural paragraph of 35–65 words with one memorable
concrete detail), followUps (two short questions for a curious reader), gaps (array
of meaningful unverified details only; no research diary, instructions or technical
failures). Every other field below is optional. Omit anything you cannot establish.
All lists below are arrays of sourced entries, each {title, detail, url} with a short
specific title (max 70), one or two useful sentences in detail (max 320), and the
literal HTTPS source supporting it. Avoid repeating a point across sections.
place is ONE such entry with the exact venue or meeting point in title, and only its
full street address including city and postcode in detail, for directions. Avoid
invented street numbers. If there's no reliable meeting point omit place.
action is ONE entry: a short verb phrase and a concise practical note linking to the
exact next step. Never suggest availability without confirmation. No checkout or
tracking links. For dates use sessions, an array of entries with an EXTRA date field
(local YYYY-MM-DD) and time (local HH:MM 24-hour only if known); title describes that
session and detail explains any difference, price or entry cutoff. Use only upcoming
confirmed occurrences. Never infer dates by extrapolating a recurring pattern.
Add photos (0–4 entries) for distinct relevant illustrated pages. Title is the exact
name of the thing pictured as on the page. Detail describes the image briefly. Use
the page URL, never a file URL. Prefer individual pages with an identifiable picture.
Use connections for named related subjects explicitly established by the source:
0–4 entries with exact public name only as title, a short statement of the relationship,
and URL proving it. Especially look for the precise host venue or park, parent site,
event, product, service, author’s book, organising company or work featured. Include
a parent park even if an activity starts at a nearby shop. Only cite true links.
"""

GUIDES = {
    "event": """
Return only {"event":{...}}. Tell me what happens on this particular day, why it is
worth going and how to get there. Confirm local date and clock time, distance or
duration, exact venue and admission. Give sessions (for a race choose only the named
distance; for a screening choose the requested showing), place (start or entrance),
action (official entry or tickets for this edition), and these lists:
schedule (2–5 stages in order, use an exact clock time as title if published, including
arrival, start and finish); route (2–4 distinctive points in order, or programme for
a performance; include the organiser's course map or programme link); entry (price
including fees, deadlines and actual status, transport or practical restrictions).
Look for a detail that changes the experience: a hill, a cut-off, an introduction,
a restored scene. Never transfer details from another distance or year. Distinguish
general entry, charity and resale. Flag an inaccurate redirect rather than linking it.
""",
    "activity": """
Return only {"activity":{...}}. Help someone imagine turning up alone for their first
time. Is this an ongoing group, a drop-in or an occasional series? Describe the
experience, effort and social feel only when documented. Find place (exact meeting
spot) and action (official group calendar, sign-up or joining instructions).
Give these lists: rhythm (regular day/time, how often, pace groups and distance or
duration, each as a short title e.g. 'Mondays at 18:30' plus clarifying detail),
firstTime (2–4 steps from arrival to what people do afterwards, who to look for,
where to leave bags if confirmed), practical (cost, kit, access, registration).
If there is a dated upcoming session give sessions too. For sporadic groups show
where the next date is published. Do not mistake an old meet for a regular fixture.
""",
    "venue": """
Return only {"venue":{...}}. Let someone picture being there. Use its ordinary name.
If direct evidence shows the place itself is primarily a café, restaurant, bar or
bakery, add foodBusiness: true inside venue and cite its name and exact location
in place. Never set this for an attraction, museum or theatre that has a café.
Make the setting vivid with an exact sight, object, sound, seat or view. Give place,
action (official visit or ticket page), and lists:
highlights (3–5 particular things to seek out with individual illustrated pages; say
where to stand, look or listen, what rewards a closer look), programme (up to three
named exhibitions, performances or special visits currently on or in the near future,
with end dates where relevant and direct listing links), visit (opening pattern and
exceptions, admission, entrances, booking, access or transit). If dates for an event
are uncertain omit it. Avoid anonymous tourist copy. Look for interior and exterior
images plus different exhibits. Never imply a collection work is on display unless
the venue confirms it. For parks include public uses and significant routes.
""",
    "workshop": """
Return only {"workshop":{...}}. Explain what someone does or makes, instructor or
organiser, level and duration. For scholarly workshops make the research question
tangible, separate attending from submitting and identify any conference requirements.
Give place if known, sessions for upcoming real dates, action (specific sign-up or call),
and lists: syllabus (2–5 concrete things taught in order, or key research questions
and programme), requirements (eligibility, prior skills, equipment, what is provided
or needed), entry (full fees, registration, cancellation or deadlines including time
zone). Separate submission dates from the date it runs. Never turn course requirements
into personal safety advice. Include illustrated pages of the tools or activities.
""",
    "service": """
Return only {"service":{...}}. Start with one worthwhile thing a person can get done
using this service. Describe the service itself, separate from its provider.
Give action (open the illustrated guide or the useful feature directly), and lists:
steps (3–5 actual actions, in order, following one real example right through to an
outcome; include feature deep links or maps, use the named use case), plans (2–4
price or access options; put price with units in title and what it buys in detail,
separate free from paid and any additional fees, UK terms when available), limits
(specific constraints, privacy defaults to check or costs a beginner could miss),
examples (up to three more distinct things to try, each with its own direct link,
e.g. a route map, feature or relevant tool). Avoid generic reviews. Check current
provider support pages. Look for actual product screenshots and diagrams.
""",
    "essay": """
Return only {"essay":{...}}. Use its real title, byline (author or authors as printed)
and published (date as printed). Set label to publication name. In about explain the
central claim with nuance and attribution. Read the original and separate what the
author argues from what the evidence establishes. No quotations or extracts. Give
action (original article) and lists: argument (2–3 distinct moves in the reasoning
in order; short descriptive titles and clear prose), evidence (1–2 revealing concrete
examples, trace a claim to an original study or primary text where possible), tension
(one precise unresolved question, objection or limit backed by evidence, no invented
debate), further (1–3 specific adjacent readings that deepen or question the central
idea, explain what reading each would add and link directly to the work). No invented
author or read-time estimate. Use only imagery genuinely published with this piece.
""",
}

SECTIONS = {
    "event": ("sessions", "schedule", "route", "entry"),
    "activity": ("sessions", "rhythm", "firstTime", "practical"),
    "venue": ("highlights", "programme", "visit"),
    "workshop": ("sessions", "syllabus", "requirements", "entry"),
    "service": ("steps", "plans", "limits", "examples"),
    "essay": ("argument", "evidence", "tension", "further"),
}


def prompt(kind, subject, previous=None):
    request = {"subject": subject, "date": datetime.now(UTC).date().isoformat()}
    if previous:
        meta = previous["meta"]
        prior = meta.get("discovery") or {}
        sessions = (prior.get(kind) or {}).get("sections", {}).get("sessions", [])
        if sessions and kind == "event":
            request["editionToRecheck"] = [session["date"] for session in sessions]
        request["priorPages"] = [
            page
            for url in [meta["link"], *(r["url"] for r in prior.get("references", [])[:4])]
            if (page := screen_research.public_page(url))
        ]
    return codex.INSTRUCTIONS + screen_research.RULES + FORMAT + GUIDES[kind] + json.dumps(request)


def session_fields(raw, today):
    value = text(raw.get("date"), 10)
    try:
        day = date.fromisoformat(value)
    except ValueError:
        return None
    if day < today or day.isoformat() != value:
        return None
    result = {"date": value}
    clock = text(raw.get("time"), 5)
    if re.fullmatch(r"(?:[01]\d|2[0-3]):[0-5]\d", clock):
        result["time"] = clock
    return result


class Guide:
    def __init__(self, kind):
        self.CATEGORY = kind

    def article(self, data, links):
        kind = self.CATEGORY
        evidence = Evidence(links)
        today = datetime.now(UTC).date()
        evidence.cite(data.get("url"), text(data.get("name")))

        def entry(raw, key):
            if not isinstance(raw, dict):
                return None
            title = text(raw.get("title"), 160)
            detail = text(raw.get("detail"), 480)
            if not title or not detail:
                return None
            extra = {}
            if key == "sessions":
                extra = session_fields(raw, today)
                if not extra:
                    return None
            gap = (
                None
                if key in ("photos", "connections")
                else f"Couldn’t confirm the source for “{title}”."
            )
            if url := evidence.cite(raw.get("url"), title, gap):
                return {"title": title, "detail": detail, "url": url, **extra}

        def entries(key):
            result = []
            for raw in objects(data.get(key))[:8]:
                if (item := entry(raw, key)) and item not in result:
                    result.append(item)
            if key == "sessions":
                result.sort(key=lambda s: (s["date"], s.get("time", "")))
            return result

        sections = {key: entries(key) for key in SECTIONS[kind]}
        if not any(sections.values()) and not data.get("action"):
            evidence.gaps.append("Only the overview could be confirmed.")
        if kind == "event" and not sections["sessions"]:
            evidence.gaps.append("No upcoming date confirmed for this event.")
        fields = {
            "label": text(data.get("label"), 120),
            "place": entry(data.get("place"), "place"),
            "action": entry(data.get("action"), "action"),
            "sections": sections,
            "connections": entries("connections"),
            "photos": entries("photos"),
        }
        if kind == "essay":
            fields.update(
                byline=text(data.get("byline")), published=text(data.get("published"), 80)
            )
        row = evidence.article(kind, data, fields)
        if fields["label"]:
            row["meta"]["hook"] = fields["label"]
        return row


FORMATS = {kind: Guide(kind) for kind in GUIDES}


async def illustrate(row, previous=None):
    from parallax import discovery_media

    meta = row["meta"]
    details = meta["discovery"]
    info = details[meta["category"]]
    pictures = details["images"]
    if previous:
        pictures.extend((previous["meta"].get("discovery") or {}).get("images", []))
    subjects = info.pop("photos")
    for group in ("highlights", "programme", "examples"):
        subjects.extend(info["sections"].get(group, []))
    subjects.append({"url": meta["link"], "title": row["title"]})
    pages = {}
    for subject in subjects:
        if (url := art._link(subject["url"])) and (
            meta["category"] != "essay" or url == meta["link"]
        ):
            pages.setdefault(url, subject["title"])
    if not pictures or len(pages) > 1:

        async def find(page, title):
            try:
                async with asyncio.timeout(15):
                    return await discovery_media.inspect({**row, "title": title}, page, None)
            except TimeoutError:
                return None

        results = await asyncio.gather(*(find(p, t) for p, t in list(pages.items())[:8]))
        for pic in results:
            if pic and len(pictures) < 6 and all(pic["url"] != p["url"] for p in pictures):
                pictures.append(pic)


async def complete(db, kind, data, links, previous=None):
    row = await screen_research.verify(db, FORMATS[kind], data, links)
    await illustrate(row, previous)
    return row


async def research(db, topic, kind, *, previous=None, focus: str = ""):
    from parallax.discoveries import generate

    def parse(raw, links):
        if raw in ("NONE", "null"):
            return None
        obj = json.loads(raw)
        if not isinstance(obj, dict) or not isinstance(obj.get(kind), dict):
            raise TypeError("Expected a guide")
        return obj[kind], links

    result = await generate(db, topic, prompt(kind, topic, previous), parse, focus=focus)
    if not result:
        return None
    row = await complete(db, kind, *result, previous)
    # A contradiction in the research itself is the only reason to take a
    # second path. No classification round on routine discoveries.
    if kind == "venue" and not previous and result[0].get("foodBusiness") is True:
        from parallax import restaurants

        place = row["meta"]["discovery"]["venue"].get("place")
        if place:
            food = await restaurants.research(db, topic, previous=row)
            if food and restaurants.same_place(food, place):
                return food
    return row


def connect(items):
    """Resolve only cited, exact names on the visible shelf, in both directions."""
    from parallax import restaurants

    dining = {}
    by_name = {}
    places = {}
    visible = {}
    for item in items:
        meta = item["meta"]
        details = meta.get("discovery") or {}
        kind = meta.get("category")
        if (
            (kind not in GUIDES and kind != "restaurant")
            or not details.get(kind)
            or meta.get("blocked")
            or meta.get("restricted")
            or meta.get("reading") == "hidden"
            or meta.get("state") == "dismissed"
        ):
            continue
        key = item["id"]
        visible[key] = details, details[kind]
        if kind == "restaurant":
            dining[key] = item
            continue
        if kind == "venue" and (place := details[kind].get("place")):
            places.setdefault((place["url"], art._words(place["detail"])), set()).add(key)
        for name in (item["title"], meta.get("topic")):
            if name:
                by_name.setdefault(art._words(name), set()).add(key)

    def relationships(info):
        for record in info.get("connections", []):
            yield record, by_name.get(art._words(record["title"]), set())
        if place := info.get("place"):
            yield place, places.get((place["url"], art._words(place["detail"])), set())
            targets = {key for key, item in dining.items() if restaurants.same_place(item, place)}
            if targets:
                record = next(
                    (
                        c
                        for c in info.get("connections", [])
                        if art._words(c["title"]) == art._words(place["title"])
                    ),
                    place,
                )
                yield record, targets

    for key, (_, info) in visible.items():
        for record, matches in relationships(info):
            if len(matches) != 1 or key in matches or not record.get("url"):
                continue
            other = next(iter(matches))
            for src, dst in ((key, other), (other, key)):
                links = visible[src][0].setdefault("relatedProfiles", [])
                if not any(link["id"] == dst for link in links):
                    links.append(
                        {
                            "id": dst,
                            "role": "mentions",
                            "context": record["detail"],
                            "url": record["url"],
                        }
                    )
