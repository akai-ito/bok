"""A named sight, its own coordinate and its credited photo stay together."""

import asyncio
import html
import json
import math
import re
import time
from html.parser import HTMLParser
from urllib.parse import urlsplit

import httpx
from defusedxml import ElementTree

from . import discovery_art as art

DATA = "https://www.wikidata.org/w/api.php"
MEDIA = "https://commons.wikimedia.org/w/api.php"
HEIGHT = "https://api.open-meteo.com/v1/elevation"
HEADERS = {"User-Agent": "BokTravel/1.0 (personal destination reader; public place metadata)"}
OPTIONAL = (httpx.HTTPError, OSError, ValueError, KeyError, IndexError, TypeError, AttributeError)


def coordinate(pair):
    if isinstance(pair, (tuple, list)) and len(pair) == 2:
        lat, lon = pair
        if all(type(x) in (int, float) for x in pair) and -90 <= lat <= 90 and -180 <= lon <= 180:
            return [round(lat, 6), round(lon, 6)]
    return None


def distance(a, b):
    lat1, lon1 = map(math.radians, a)
    lat2, lon2 = map(math.radians, b)
    h = (
        math.sin((lat1 - lat2) / 2) ** 2
        + math.cos(lat1) * math.cos(lat2) * math.sin((lon1 - lon2) / 2) ** 2
    )
    return 12742 * math.asin(min(1, math.sqrt(h)))


_wait_until = 0.0


async def public(client, url, **params):
    global _wait_until
    if url in (DATA, MEDIA) and time.monotonic() < _wait_until:
        raise ValueError("Public metadata on cooldown")
    # Only public gazetteer terms, file names and published trail points.
    async with client.stream("GET", url, params=params, headers=HEADERS) as response:
        if response.status_code == 429 and url in (DATA, MEDIA):
            _wait_until = time.monotonic() + max(60, int(response.headers.get("retry-after", "60")))
        response.raise_for_status()
        body = bytearray()
        async for chunk in response.aiter_bytes():
            body.extend(chunk)
            if len(body) > 4 * 1024 * 1024:
                raise ValueError("Response too large")
        return json.loads(body)


def claim(entity, key):
    values = [
        c["mainsnak"]["datavalue"]["value"]
        for c in entity["claims"].get(key, [])
        if c.get("rank") != "deprecated" and "datavalue" in c["mainsnak"]
    ]
    return values[0] if values else None


def names(stop):
    return list(dict.fromkeys([stop["name"], *stop["aliases"]]))


def plain(raw):
    return " ".join(html.unescape(re.sub("<[^>]*>", " ", raw)).split())


def match(stop, entities, center):
    keys = {art._words(n) for n in names(stop)}
    matches = {}
    for key, entity in entities.items():
        if not re.fullmatch("Q[0-9]+", key) or not entity.get("claims"):
            continue
        labels = [row["title"] for row in entity.get("sitelinks", {}).values()]
        labels.extend(row["value"] for row in entity.get("labels", {}).values())
        labels.extend(row["value"] for rows in entity.get("aliases", {}).values() for row in rows)
        if not keys.intersection(art._words(label) for label in labels):
            continue
        point = claim(entity, "P625")
        if not point or not point.get("globe", "").endswith("/Q2"):
            continue
        pair = coordinate([point.get("latitude"), point.get("longitude")])
        if pair and distance(center, pair) <= 100:
            matches[key] = (pair, key, claim(entity, "P18"))
    if len(matches) == 1:
        return next(iter(matches.values()))
    return None


async def entities_for(client, stops, center):
    titles = list(dict.fromkeys(n for stop in stops for n in names(stop) if "|" not in n))
    params = {
        "action": "wbgetentities",
        "props": "claims|labels|aliases|sitelinks",
        "sitefilter": "enwiki",
        "languages": "en",
        "format": "json",
    }
    data = await public(client, DATA, sites="enwiki", titles="|".join(titles[:48]), **params)
    entities = data["entities"]
    ids = set()
    pending = [s for s in stops if not match(s, entities, center)]
    for name in list(dict.fromkeys(s["name"] for s in pending))[:3]:
        await asyncio.sleep(2.5)
        try:
            found = await public(
                client,
                DATA,
                action="wbsearchentities",
                search=name,
                language="en",
                type="item",
                format="json",
                limit=4,
            )
        except OPTIONAL:
            break
        for row in found["search"]:
            if re.fullmatch(r"Q[0-9]+", row["id"]) and art._words(name) in {
                art._words(row.get("label", "")),
                art._words(row.get("match", {}).get("text", "")),
            }:
                ids.add(row["id"])
    if ids:
        try:
            data = await public(client, DATA, ids="|".join(sorted(ids)), **params)
            entities.update(data["entities"])
        except OPTIONAL:
            pass
    return entities


async def commons(client, files):
    if not files:
        return {}
    data = await public(
        client,
        MEDIA,
        action="query",
        format="json",
        titles="|".join("File:" + x for x in files),
        prop="imageinfo",
        iiprop="url|extmetadata|size|mime",
        iiextmetadatafilter="Artist|LicenseShortName|LicenseUrl",
        iiurlwidth=1280,
    )
    photos = {}
    for row in data["query"]["pages"].values():
        try:
            value = row["imageinfo"][0]
            meta = value["extmetadata"]
            author = plain(meta["Artist"]["value"])
            licence = plain(meta["LicenseShortName"]["value"])
            if (
                not author
                or len(author) > 250
                or not licence.startswith(("CC BY", "CC0", "Public domain"))
            ):
                continue
            url = art._link(value["thumburl"].split("?")[0])
            source = art._link(value["descriptionurl"])
            if (
                not url
                or not source
                or urlsplit(url).hostname not in {"upload.wikimedia.org", "thumb.wikimedia.org"}
                or urlsplit(source).hostname != "commons.wikimedia.org"
            ):
                continue
            # Use the provider's sized derivative with dimensions and attribution.
            # The reader decodes the same bounded image it enlarges.
            if (
                value["mime"] in art.FORMATS
                and 300 <= value["thumbwidth"] <= 1600
                and 180 <= value["thumbheight"] <= 2400
            ):
                photos[row["title"].removeprefix("File:").replace("_", " ")] = {
                    "url": url,
                    "source": source,
                    "title": f"{author} · {licence}",
                }
        except OPTIONAL:
            continue
    return photos


async def landmarks(client, stops, center):
    entities = await entities_for(client, stops, center)
    files = {}
    for stop in stops:
        found = match(stop, entities, center)
        if found:
            coord, key, filename = found
            stop.update(point=coord, locationUrl=f"https://www.wikidata.org/wiki/{key}")
            if (
                filename
                and filename.lower().endswith((".jpg", ".jpeg", ".png", ".webp"))
                and "|" not in filename
            ):
                files.setdefault(filename.replace("_", " "), []).append(stop)
    for filename, pic in (await commons(client, files)).items():
        for stop in files.get(filename, []):
            stop["photo"] = {**pic, "title": stop["name"] + " · " + pic["title"]}


class Downloads(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.page = page
        self.files = set()

    def handle_starttag(self, tag, attrs):
        if (
            tag == "a"
            and (url := art._link(dict(attrs).get("href"), self.page))
            and urlsplit(url).hostname == urlsplit(self.page).hostname
            and url.lower().endswith(".gpx")
        ):
            self.files.add(url)


def track(xml, center):
    root = ElementTree.fromstring(xml, forbid_dtd=True)
    segments = root.findall("{*}trk/{*}trkseg")
    if len(segments) != 1:
        return None
    points, heights = [], []
    for raw in segments[0].findall("{*}trkpt"):
        pair = coordinate([float(raw.attrib["lat"]), float(raw.attrib["lon"])])
        if not pair or distance(center, pair) > 100 or (points and distance(points[-1], pair) > 3):
            return None
        points.append(pair)
        if ele := raw.findtext("{*}ele"):
            heights.append(float(ele))
    if len(points) < 3 or len(points) > 12000:
        return None
    samples = sorted({round(i * (len(points) - 1) / 399) for i in range(400)})
    result = {"points": [points[i] for i in samples]}
    if len(heights) == len(points) and all(-500 < x < 9000 for x in heights):
        result["elevations"] = [heights[i] for i in samples]
    return result


async def trail(client, page, content, center):
    parser = Downloads(page)
    parser.feed(content.decode("utf-8", "replace"))
    if len(parser.files) != 1:
        return None
    url = parser.files.pop()
    response = await art._fetch(url, image=False, gpx=True)
    if not response:
        return None
    try:
        result = track(response[1], center)
    except ElementTree.ParseError:
        return None
    if not result:
        return None
    result["url"] = url
    points = result["points"]
    if "elevations" not in result:
        sample = sorted({round(i * (len(points) - 1) / 79) for i in range(80)})
        try:
            data = await public(
                client,
                HEIGHT,
                latitude=",".join(str(points[i][0]) for i in sample),
                longitude=",".join(str(points[i][1]) for i in sample),
            )
            values = data["elevation"]
            if len(values) == len(sample) and all(-500 < x < 9000 for x in values):
                result.update(elevations=values, terrain=True)
        except OPTIONAL:
            pass
    return result
