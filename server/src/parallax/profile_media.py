"""Illustrate an exact product or example using only its checked public sources."""

import asyncio
import re
from html.parser import HTMLParser
from urllib.parse import unquote, urlsplit

from . import discovery_art as art


class Samples(HTMLParser):
    def __init__(self, page):
        super().__init__()
        self.page = page
        self.urls = set()

    def handle_starttag(self, tag, attrs):
        if tag in ("source", "audio", "a"):
            raw = dict(attrs).get("href" if tag == "a" else "src")
            if url := art._link(raw, self.page):
                self.urls.add(url)


def candidates(page, body, name, subject, person=False):
    """Prefer dedicated images. Don't put a generic company logo on every product."""
    parser = art._Page()
    try:
        parser.feed(body.decode("utf-8", "replace"))
        parser.close()
    except (AssertionError, ValueError):
        return []
    title = art._words(" ".join(parser.titles))
    label = art._words(name)
    brand = art._words(subject)
    terms = {s for s in label.split() if len(s) >= 4 and s not in brand.split()}
    ranked = {}
    captions = {}
    for src, alt, share in parser.images:
        if not src:
            continue
        # Some CDNs append a caption or build timestamp to a static asset.
        # Request the public image path without transmitting that metadata.
        src = re.sub(r"(?i)(?<=[.](?:jpg|png))\?(?:name=[^&#]{1,160}|[0-9]{8,16})$", "", src)
        url = art._link(src, page)
        if not url:
            continue
        path = unquote(urlsplit(url).path)
        if re.search(
            r"(?i)\b(logo|icon|sprite|placeholder|avatar|favicon|default)\b|\.svg", path + " " + alt
        ):
            continue
        words = art._words(path.rsplit("/", 1)[-1] + " " + alt)
        exact = bool(label) and (
            f" {label} " in f" {words} " or label.replace(" ", "") in words.split()
        )
        if person and not exact:
            continue
        view = re.search(r"\b(front|back|rear|interior)\b", art._words(alt))
        if view and brand and f" {brand} " in f" {art._words(alt)} ":
            captions[url] = alt[:170]
            ranked[url] = 7
        elif exact:
            ranked[url] = 6
        elif terms.intersection(words.split()) and (brand in title or label in title):
            ranked[url] = 4
        elif share and (label in title or brand in title):
            ranked[url] = 3
    return [(url, captions.get(url)) for url in sorted(ranked, key=ranked.get, reverse=True)]


async def illustrate(row, previous=None):
    meta = row["meta"]
    details = meta["discovery"]
    kind = meta["category"]
    profile = details[kind]
    images = details["images"]
    if previous:
        images.extend(previous["meta"]["discovery"].get("images", []))
    cache = {}
    limit = asyncio.Semaphore(5)

    async def fetch(url, image):
        async with limit:
            return await art.fetch(url, image=image)

    async def load(url, image=False):
        key = url, image
        if key not in cache:
            cache[key] = asyncio.create_task(fetch(url, image))
        return await cache[key]

    async def picture(obj, person=False):
        url = art._link(obj["url"])
        if not url or not (body := await load(url)):
            return
        views = set()
        for image, caption in candidates(url, body, obj["title"], row["title"], person)[:5]:
            if "art" in obj:
                if not caption or person or len(views) >= 3:
                    break
                view = re.search(r"\b(front|back|rear|interior)\b", art._words(caption))
                if not view or view[0] in views:
                    continue
            dims = await load(image, True)
            if dims and (not person or 0.52 < dims[0] / dims[1] < 1.4):
                photo = {
                    "title": caption or (obj["title"] + " · " + urlsplit(url).hostname)[:140],
                    "url": image,
                    "source": url,
                }
                if "art" in obj:
                    obj.setdefault("views", []).append(photo)
                else:
                    obj["art"] = photo
                if not caption or person:
                    return
                if match := re.search(r"\b(front|back|rear|interior)\b", art._words(caption)):
                    views.add(match[0])

    async def check(sample):
        page = art._link(sample["url"])
        if not page or not (body := await load(page)):
            return
        index = Samples(page)
        try:
            index.feed(body.decode("utf-8", "replace"))
            index.close()
        except (ValueError, AssertionError):
            return
        if sample["audio"] in index.urls:
            profile["samples"].append(sample)

    products = profile.get("products") or profile.get("examples", [])
    people = profile.get("people", [])
    samples = profile.get("samples", [])
    if samples:
        profile["samples"] = []
    lead = {"title": row["title"], "url": meta["link"]}
    try:
        async with asyncio.timeout(22):
            await asyncio.gather(
                *(check(x) for x in samples[:4]),
                *(picture(x) for x in products[:6]),
                *(picture(x, True) for x in people[:8]),
                *([] if images else [picture(lead)]),
            )
    except TimeoutError:
        pass
    if samples:
        profile["samples"].sort(key=samples.index)
        if not profile["samples"]:
            profile["gaps"].append("Spoken samples linked from the developer’s page")
    seen = set()
    for obj in products + people:
        if media := obj.get("art"):
            if media["url"] in seen:
                del obj["art"]
            seen.add(media["url"])
    if not images:
        cover = next((obj["art"] for obj in products if "art" in obj), lead.get("art"))
        if cover:
            images.append(cover)
        else:
            # Prefer another checked description of this exact subject, e.g.
            # a launch page, before relying on an official masthead preview.
            more = [
                {"title": row["title"], "url": obj["url"]}
                for obj in [
                    profile.get("maker"),
                    profile.get("finding"),
                    *profile.get("news", []),
                    *profile.get("work", []),
                ]
                if obj and obj["url"] != meta["link"]
            ][:5]
            try:
                async with asyncio.timeout(10):
                    await asyncio.gather(*(picture(obj) for obj in more))
            except TimeoutError:
                pass
            if cover := next((obj["art"] for obj in more if "art" in obj), None):
                images.append(cover)
            elif preview := await art.publisher_art(row, kind):
                images.append(preview)
    return row
