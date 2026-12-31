"""Travel discoveries anchored to named places and first-party routes."""

import asyncio
import json
import re
from urllib.parse import unquote, urlsplit

import httpx

from parallax import discovery_art as art
from parallax import travel_assets as assets
from parallax.prompts import discoveries as prompts
from parallax.store import stamp


def pages(previous):
    meta = previous["meta"]
    return [meta["link"]]


def text(value, limit=500):
    if (
        isinstance(value, str)
        and len(value.strip()) <= limit
        and not re.search(r"(?i)https?://|\]\(|<img\b", value)
    ):
        return value.strip()
    return ""


def labels(values, limit=100):
    if not isinstance(values, list):
        return []
    return list(dict.fromkeys(s for raw in values if (s := text(raw, limit))))


def article(data, links):
    from parallax.discovery_context import checked_link, topic_key

    observed = {checked_link(link.get("url")) for link in links if isinstance(link, dict)}

    def verified(url):
        key = checked_link(url)
        return key if key and key in observed else None

    title = text(data.get("name"), 100)
    about = text(data.get("about"), 950)
    page = verified(data.get("url"))
    if not page and (main := checked_link(data.get("url"))):
        # Cite an observed guide from the publisher when search never opened its homepage.
        for outing in data.get("experiences") or []:
            if (
                isinstance(outing, dict)
                and (guide := verified(outing.get("url")))
                and urlsplit(main).hostname == urlsplit(guide).hostname
            ):
                page = guide
                break
    if not title or not page or not about:
        raise ValueError("Missing primary destination evidence")
    trips = []
    for raw in data.get("experiences") or []:
        if not isinstance(raw, dict) or not (url := verified(raw.get("url"))):
            continue
        trip = {
            "url": url,
            "label": text(raw.get("label"), 48),
            "title": text(raw.get("title"), 140),
            "about": text(raw.get("about"), 1100),
            "facts": labels(raw.get("facts"))[:4],
            "stops": [],
            "visit": [],
            "gaps": labels(raw.get("gaps"), 350)[:4],
            "photos": [],
        }
        if not all(trip[k] for k in ("label", "title", "about")) or any(
            t["label"] == trip["label"] for t in trips
        ):
            continue
        for stop in raw.get("stops") or []:
            if not isinstance(stop, dict) or not (src := verified(stop.get("url"))):
                continue
            name = text(stop.get("name"), 90)
            if name and not any(s["name"] == name for s in trip["stops"]):
                trip["stops"].append(
                    {
                        "name": name,
                        "aliases": labels(stop.get("aliases"), 90)[:3],
                        "note": text(stop.get("note")),
                        "url": src,
                    }
                )
            if len(trip["stops"]) >= 5:
                break
        for row in raw.get("visit") or []:
            if not isinstance(row, dict):
                continue
            if not (src := verified(row.get("url"))):
                if title_omitted := text(row.get("title"), 100):
                    trip["gaps"].append(title_omitted + " · No verified source")
                continue
            if (heading := text(row.get("title"), 100)) and (body := text(row.get("text"), 750)):
                trip["visit"].append({"title": heading, "text": body, "url": src})
            if len(trip["visit"]) >= 6:
                break
        trips.append(trip)
        if len(trips) >= 3:
            break
    if not trips:
        raise ValueError("No sourced outings")
    now = stamp()
    travel = {"region": text(data.get("region"), 100), "experiences": trips, "checked": now}
    if (url := verified(data.get("seasonUrl"))) and (season := text(data.get("season"), 750)):
        travel.update(season=season, seasonUrl=url)
    return {
        "id": topic_key("travel", title),
        "title": title,
        "date": now,
        "kind": "discovery",
        "body": about,
        "source": text(data.get("publisher"), 120) or urlsplit(page).hostname,
        "meta": {
            "category": "travel",
            "topic": title,
            "state": "new",
            "link": page,
            "hook": about,
            "discovery": {
                "travel": travel,
                "images": [],
                "origins": [],
                "references": [],
                "followUps": labels(data.get("followUps"), 230)[:3],
            },
        },
    }


def matches(raw, name):
    words = art._words(unquote(raw))
    term = art._words(name)
    return len(term) >= 4 and f" {term} " in f" {words} "


async def publisher(trip, contents):
    seen = set()
    candidates = []
    for page in dict.fromkeys([trip["url"], *[s["url"] for s in trip["stops"]]]):
        if not (content := contents.get(page)):
            continue
        parser = art._Page()
        try:
            parser.feed(content.decode("utf-8", "replace"))
        except (ValueError, AssertionError):
            continue
        for raw, alt, share in parser.images:
            url = art._link(raw, page)
            if not url or url in seen:
                continue
            filename = unquote(urlsplit(url).path.split("/")[-1])
            if re.search(
                r"logo|banner|favicon|sprite|icon|placeholder|\.svg|avatar|tracking",
                filename + " " + alt,
                re.IGNORECASE,
            ):
                continue
            specific = [
                s
                for s in trip["stops"]
                if any(matches(alt, n) or matches(filename, n) for n in assets.names(s))
            ]
            # Multi-stop tour banners identify the outing, never an individual sight.
            target = specific[0] if len(specific) == 1 else None
            if not target and not (
                page == trip["url"]
                and share
                and any(
                    matches(t, trip["label"]) or matches(trip["title"], t.split("|")[0].strip())
                    for t in parser.titles
                )
            ):
                continue
            if target and target.get("photo"):
                continue
            seen.add(url)
            title = (target["name"] if target else trip["title"]) + " · " + urlsplit(page).hostname
            candidates.append((target, {"title": title, "url": url, "source": page}))
    for target, pic in candidates[:8]:
        if target and target.get("photo") or not target and trip["photos"]:
            continue
        if await art.fetch(pic["url"], image=True):
            if target:
                target["photo"] = pic
            else:
                trip["photos"].append(pic)


async def collect(client, trips, center):
    async def load(page):
        if art._link(page) and not urlsplit(page).path.lower().endswith(".pdf"):
            return await art.fetch(page, image=False)

    urls = list(dict.fromkeys(t["url"] for t in trips))
    urls.extend(
        u for u in dict.fromkeys(s["url"] for t in trips for s in t["stops"]) if u not in urls
    )
    contents = dict(zip(urls, await asyncio.gather(*(load(u) for u in urls)), strict=True))

    async def route(trip):
        page = trip["url"]
        if center and contents.get(page):
            try:
                if result := await assets.trail(client, page, contents[page], center):
                    trip["track"] = result
            except assets.OPTIONAL:
                pass

    await asyncio.gather(*(route(t) for t in trips))
    return contents


async def finish(row, data, previous=None):
    details = row["meta"]["discovery"]
    trips = details["travel"]["experiences"]
    center = assets.coordinate(data.get("center"))
    stops = [s for t in trips for s in t["stops"]]

    async def locate(client):
        if stops and center:
            try:
                await assets.landmarks(client, stops, center)
            except assets.OPTIONAL:
                pass

    try:
        async with asyncio.timeout(42), httpx.AsyncClient(timeout=7, trust_env=False) as client:
            contents, _ = await asyncio.gather(collect(client, trips, center), locate(client))
            await asyncio.gather(*(publisher(t, contents) for t in trips))
    except TimeoutError:
        pass
    for trip in trips:
        if track := trip.get("track"):
            # A namesake ridge in the same range is still the wrong landmark.
            for stop in trip["stops"]:
                if (point := stop.get("point")) and min(
                    assets.distance(point, p) for p in track["points"]
                ) > 1.2:
                    for key in ("point", "locationUrl", "photo"):
                        stop.pop(key, None)
    if previous:
        # A previously credited lead remains on the shelf and available in the reader.
        details["images"] = previous["meta"]["discovery"].get("images", [])[:4]
    if not details["images"]:
        for trip in trips:
            gallery = [s["photo"] for s in trip["stops"] if s.get("photo")] + trip["photos"]
            if gallery:
                details["images"] = [gallery[0]]
                break
    return row


async def research(db, topic, *, previous=None, focus: str = ""):
    from parallax.discoveries import generate

    def parse(raw, links):
        if raw in ("NONE", "null"):
            return None
        data = json.loads(raw).get("travel")
        if not isinstance(data, dict):
            raise TypeError("Expected a destination")
        return article(data, links), data

    result = await generate(
        db, topic, prompts.travel(topic, pages(previous) if previous else [], focus=focus), parse
    )
    return await finish(*result, previous=previous) if result else None


async def refresh(db, previous, *, focus: str = ""):
    from parallax import discoveries
    from parallax.discovery_context import topic_category

    meta = previous["meta"]
    if (
        previous["kind"] != "discovery"
        or meta.get("reading") == "hidden"
        or meta.get("restricted")
        or meta.get("state") == "dismissed"
        or (meta.get("category") or topic_category(previous)) != "travel"
    ):
        return False
    row = await research(db, meta["topic"], previous=previous, focus=focus)
    return bool(row and discoveries.backfill(db, previous, row, "travel"))
