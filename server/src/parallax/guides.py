"""Research a public event, recurring activity, venue, class, service or essay."""

import asyncio
import json
import re
from datetime import UTC, date, datetime

from parallax import discovery_art as art
from parallax import screen_research
from parallax.prompts import discoveries as prompts
from parallax.screen_research import Evidence, objects, text

SECTIONS = {
    "event": ("sessions", "schedule", "route", "entry"),
    "activity": ("sessions", "rhythm", "firstTime", "practical"),
    "venue": ("highlights", "programme", "visit"),
    "workshop": ("sessions", "syllabus", "requirements", "entry"),
    "service": ("steps", "plans", "limits", "examples"),
    "essay": ("argument", "evidence", "tension", "further"),
}


def public_subject(kind: str, subject: str, previous=None) -> dict:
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
    return request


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


FORMATS = {kind: Guide(kind) for kind in SECTIONS}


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

    prompt = prompts.guide(
        FORMATS[kind].CATEGORY, public_subject(kind, topic, previous), focus=focus
    )
    result = await generate(db, topic, prompt, parse)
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
            (kind not in FORMATS and kind != "restaurant")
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
