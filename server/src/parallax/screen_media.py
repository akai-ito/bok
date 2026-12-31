"""Second pass for artwork, work-specific pages and trailers. Public data only."""

import asyncio
import json
import re
from urllib.parse import parse_qs, urlsplit

import httpx

from parallax import discovery_art as art
from parallax.models import ModelError, Task, codex
from parallax.screen_research import RULES, Evidence, candidates, objects, text

GUIDE = """
This is a focused media search for previously identified public works.
Look up each EXACT work separately with title, filmmaker and production year where
known. A festival year is not necessarily the film year. Try original-language names.
For each film, find an official YouTube trailer or teaser from the studio, artist,
filmmaker, festival, distributor or an established trailer publisher. Search
site:youtube.com/watch with the exact title and filmmaker. For shorts include Vimeo.
Video pages do not need to play in the research tool. Use exact links from search
when the result itself establishes the title, channel and work. Bok will separately
query the provider for the actual title and uploader. Never guess an ID. Avoid
fan edits, reviews, unrelated namesakes, full movies, compilations and recaps.
For TV pick the FIRST season trailer. For a film collection choose the trailer of
the FIRST film. Do not confuse cinema with TV remakes. Verify the year and cast.
For each festival selection seek a page devoted to the individual work with a
production still or poster, especially if currently missing. Try the filmmaker,
official distributor, sales agent, a second festival or a curated catalogue such
as MUBI. Look beyond the original listing. Open pages with literal URLs. No general
programme, generic homepages, news articles about multiple works or social feeds.
If it's a concert, talk or performance, find the exact act's official page. Do
not return unrelated trailers. Every page and clip is optional.
Return ONLY JSON {"works":[{"title":"copy the supplied title exactly",
"pages":["up to 3 individual HTTPS pages with artwork in preference order"],
"videos":[{"url":"YouTube watch or Vimeo URL","channel":"uploader name",
"title":"video title exactly as listed","work":"film title as printed in the
trailer, including local or release title if different"}]}]}.
Only give works, pages and videos that you matched confidently. Prefer a real
official trailer over a teaser. Give up to two good video candidates per work.
Batch related searches. Finish in roughly twelve searches. No extra commentary.
"""


def subjects(row):
    info = row["meta"]["discovery"]
    if film := info.get("film"):
        return [
            {
                "title": row["title"],
                "kind": film["kind"],
                "year": film["year"],
                "credit": film["credits"],
                "cast": film["cast"],
                "first": film["order"][0]["title"] if film["order"] else None,
                "trailer": film.get("trailer"),
                "artwork": bool(info["images"]),
            }
        ]
    programme = info.get("festival", {}).get("programme") or {}
    return [
        {
            **{k: pick.get(k) for k in ("title", "credit", "detailUrl", "trailer", "duration")},
            "artwork": bool(pick.get("art")),
            "festivalYear": programme["year"],
        }
        for pick in programme.get("picks", [])
    ]


async def search(db, row):
    from parallax.discoveries import generate

    works = subjects(row)
    if not works:
        return [], []
    query = json.dumps({"subject": row["title"], "works": works}, ensure_ascii=False)

    def parse(raw, links):
        obj = json.loads(raw)
        return (obj.get("works", []) if isinstance(obj, dict) else []), links

    try:
        return await generate(
            db,
            row["title"],
            codex.INSTRUCTIONS + RULES + GUIDE + query,
            parse,
            task=Task.DISCOVERY_MEDIA,
        )
    except (ModelError, TimeoutError):
        # Missing media must never discard an otherwise useful article.
        return [], []


def video_link(raw):
    if not isinstance(raw, str):
        return None
    try:
        p = urlsplit(raw)
        if p.scheme != "https" or p.netloc != p.hostname:
            return None
        if p.hostname in ("www.youtube.com", "youtube.com", "m.youtube.com"):
            if p.path == "/watch":
                ids = parse_qs(p.query).get("v", [])
                key = ids[0] if len(ids) == 1 else ""
            else:
                key = p.path.removeprefix("/embed/") if p.path.startswith("/embed/") else ""
        elif p.hostname == "youtu.be":
            key = p.path[1:]
        elif p.hostname in ("vimeo.com", "www.vimeo.com", "player.vimeo.com") and re.fullmatch(
            r"/(?:video/)?[0-9]{5,13}", p.path
        ):
            return "https://vimeo.com/" + p.path.split("/")[-1]
        else:
            return None
        if re.fullmatch(r"[A-Za-z0-9_-]{11}", key):
            return "https://www.youtube.com/watch?v=" + key
    except ValueError:
        return None
    return None


async def metadata(client, url):
    # Fixed provider endpoint. Never load the returned embed HTML.
    endpoint = (
        "https://vimeo.com/api/oembed.json"
        if url.startswith("https://vimeo.com/")
        else "https://www.youtube.com/oembed"
    )
    try:
        async with client.stream("GET", endpoint, params={"url": url, "format": "json"}) as r:
            if r.status_code != 200 or "json" not in r.headers.get("content-type", ""):
                return None
            body = bytearray()
            async for chunk in r.aiter_bytes():
                body.extend(chunk)
                if len(body) > 64000:
                    return None
            record = json.loads(body)
            if isinstance(record, dict) and record.get("type") == "video":
                return record
    except (ValueError, httpx.HTTPError):
        pass
    return None


def matches_video(work, video, record):
    title = art._words(text(record.get("title"), 350))
    author = art._words(text(record.get("author_name")))
    if (
        not title
        or not author
        or not re.search(r"\b(trailer|teaser|bande annonce|avance|traileroficial)\b|予告", title)
    ):
        return False
    if re.search(
        r"\b(fan made|fanmade|concept trailer|reaction|review|breakdown|recap|parody|gameplay|mashup)\b",
        title,
    ):
        return False
    if re.search(r"\b(?:season|series|s) ?0*(?:[2-9]|[1-9][0-9]+)\b", title):
        return False
    expected = (
        work["first"] if work.get("kind") == "collection" and work.get("first") else work["title"]
    )
    label = art._words(expected)
    other = art._words(text(video.get("work")))
    claimed = art._words(text(video.get("channel")))
    named = art._words(text(video.get("title"), 350))
    if claimed and claimed != author:
        return False
    if work.get("year") and (year := re.match(r"\d{4}", work["year"])):
        years = re.findall(r"\b(?:19|20)\d{2}\b", title)
        if years and year[0] not in years:
            return False
    if label and f" {label} " in f" {title} ":
        return True
    # A local release title must be corroborated by uploader and video title.
    return bool(
        other
        and (
            f" {other} " in f" {title} "
            or (not other.isascii() and len(other) >= 4 and other in title)
        )
        and named == title
        and claimed == author
        and (
            len(set(label.split()) & set(other.split())) >= 2
            or (not work.get("kind") and (label.startswith(other + " ") or not other.isascii()))
        )
    )


async def page_art(name, page):
    if not art._link(page) or not (body := await art.fetch(page, image=False)):
        return None
    for image in candidates(body, page, name, "pick")[:3]:
        if size := await art.fetch(image, image=True):
            return {
                "title": f"{name} · {urlsplit(page).hostname}"[:140],
                "url": image,
                "source": page,
            }, size[0] / size[1]
    return None


def preserve_pick(pick, old):
    if art._words(pick["title"]) != art._words(old["title"]):
        return
    if (
        pick.get("credit")
        and old.get("credit")
        and art._words(pick["credit"]) != art._words(old["credit"])
    ):
        return
    if old.get("art"):
        pick["art"] = old["art"]
        pick["aspect"] = old.get("aspect")
    if not pick.get("trailer") and video_link(old.get("trailer")):
        pick["trailer"] = old["trailer"]
    if not pick.get("detailUrl") and old.get("detailUrl"):
        pick["detailUrl"] = old["detailUrl"]


async def enrich(row, media, links, previous=None):
    info = row["meta"]["discovery"]
    film = info.get("film")
    programme = (info.get("festival") or {}).get("programme") or {}
    targets = [film] if film else programme.get("picks", [])
    old = (previous or {}).get("meta", {}).get("discovery", {})
    old_programme = (old.get("festival") or {}).get("programme") or {}
    if programme and old_programme.get("year") == programme["year"]:
        for pick in targets:
            for earlier in old_programme["picks"]:
                preserve_pick(pick, earlier)

    if film and not film.get("trailer"):
        earlier = old.get("film") or {}
        if earlier.get("kind") == film["kind"] and earlier.get("year") == film["year"]:
            film["trailer"] = video_link(earlier.get("trailer"))
    evidence = Evidence(links)
    verified = {art._words(text(v.get("title"))): v for v in objects(media)}
    work_items = subjects(row)

    async def check(work, obj):
        name = work["title"]
        found = verified.get(art._words(name), {})
        pages = found.get("pages")
        pages = pages if isinstance(pages, list) else []
        extra = []
        for candidate in pages[:3]:
            if (
                (page := evidence.cite(candidate, name))
                and page != programme.get("url")
                and page not in extra
            ):
                extra.append(page)
        if not film and not obj.get("detailUrl") and extra:
            obj["detailUrl"] = extra[0]
        if not film and obj.get("detailUrl") and obj["detailUrl"] not in extra:
            extra.append(obj["detailUrl"])
        if not (info["images"] if film else obj.get("art")):
            for page in extra:
                if picture := await page_art(name, page):
                    if film:
                        info["images"] = [picture[0]]
                    else:
                        obj["art"], obj["aspect"] = picture
                        obj["detailUrl"] = page
                    break

        videos = objects(found.get("videos"))[:3]
        existing = obj.get("trailer")
        if existing and video_link(existing):
            videos = [*videos, {"url": existing}]
            obj["trailer"] = None
        checked = set()
        for video in videos:
            url = video_link(video.get("url"))
            if not url or url in checked:
                continue
            checked.add(url)
            result = await metadata(client, url)
            if not result or not matches_video(work, video, result):
                continue
            obj["trailer"] = url
            if not (info["images"] if film else obj.get("art")):
                thumb = art._link(result.get("thumbnail_url"))
                if (
                    thumb
                    and urlsplit(thumb).hostname in {"i.ytimg.com", "i.vimeocdn.com"}
                    and (size := await art.fetch(thumb, image=True))
                ):
                    picture = {
                        "title": f"{name} · {result['author_name']}"[:140],
                        "url": thumb,
                        "source": url,
                    }
                    if film:
                        info["images"] = [picture]
                    else:
                        obj["art"], obj["aspect"] = picture, size[0] / size[1]
            break

    try:
        async with asyncio.timeout(32), httpx.AsyncClient(trust_env=False, timeout=5) as client:
            await asyncio.gather(*(check(w, t) for w, t in zip(work_items, targets, strict=True)))
    except TimeoutError:
        pass
    refs = {
        ref["url"]: ref["title"]
        for ref in info["references"]
        if not video_link(ref["url"]) and not ref["title"].startswith("Trailer · ")
    }
    details = [pick.get("detailUrl") for pick in targets]
    pictures = [(pick.get("art") or {}).get("url") for pick in targets]
    for pick in targets:
        if pick.get("detailUrl") and details.count(pick["detailUrl"]) > 1:
            pick["sharedPage"] = True
            refs[pick["detailUrl"]] = "Programme coverage"
        if pick.get("art") and pictures.count(pick["art"]["url"]) > 1:
            pick.pop("art", None)
            pick.pop("aspect", None)
    for work, obj in zip(work_items, targets, strict=True):
        if url := obj.get("detailUrl"):
            refs.setdefault(url, work["title"])
        if url := obj.get("trailer"):
            refs.setdefault(url, "Trailer · " + work["title"])
        if (picture := obj.get("art")) and not info["images"]:
            info["images"] = [picture]
    info["references"] = [
        {"title": title, "url": url} for url, title in refs.items() if url != row["meta"]["link"]
    ]
    if film and film.get("trailer"):
        film["gaps"] = [gap for gap in film["gaps"] if "trailer" not in gap.lower()]
    return row
