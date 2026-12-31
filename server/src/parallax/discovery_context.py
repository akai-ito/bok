"""Local selection from incoming exchanges. Public research sees one subject only."""

import asyncio
import json
import logging
import re
from datetime import UTC, date, datetime
from typing import Literal, get_args

from pydantic import BaseModel, ConfigDict, Field, HttpUrl, ValidationError

from parallax import (
    books,
    discoveries,
    discovery_art,
    festivals,
    films,
    guides,
    memory,
    profile_research,
    restaurants,
    screen_research,
    setup,
    travel,
)
from parallax.mail import identifier
from parallax.models import ModelError
from parallax.prompts import discoveries as prompts
from parallax.store import stamp


class Topic(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    item: int = Field(ge=1)
    subject: str = Field(min_length=2, max_length=90)
    category: Literal[
        "company",
        "book",
        "essay",
        "travel",
        "event",
        "festival",
        "restaurant",
        "activity",
        "venue",
        "film",
        "technology",
        "workshop",
        "service",
    ]
    public: Literal[True]
    why: str = Field(default="", max_length=400)
    changed: bool = False
    priority: Literal[0, 1, 2] = 1


class Reference(BaseModel):
    title: str = Field(min_length=2, max_length=140)
    url: HttpUrl


class Picture(Reference):
    source: HttpUrl


class Entry(discoveries.Finding):
    body: str = Field(min_length=40, max_length=2400)
    why: str = ""  # Only the local selector knows why this item matters.
    references: list[Reference] = Field(default_factory=list, max_length=6)
    images: list[Picture] = Field(default_factory=list, max_length=4)
    followUps: list[str] = Field(min_length=1, max_length=3)


def words(text):
    return " ".join(re.findall(r"[^\W_]+", text.casefold()))


def topic_key(category, subject):
    return identifier("discovery", category, words(subject))


def topic_category(item):
    """A checked reader takes precedence over the category in the original ID."""
    meta = item["meta"]
    explicit = meta.get("category")
    if explicit in get_args(Topic.model_fields["category"].annotation) and (
        meta.get("discovery") or {}
    ).get(explicit):
        return explicit
    subject = meta.get("topic")
    if subject and item["meta"].get("discovery"):
        for category in get_args(Topic.model_fields["category"].annotation):
            if item["id"] == topic_key(category, subject):
                return category
    return None


def known_keys(db):
    """Look up existing IDs locally, including corrected readers and cited names.

    Keep different readers, branches and editions separate. An ambiguous alias
    cannot join two subjects. A hidden record still owns its exact name.
    """
    found = {}
    with db.db() as conn:
        records = conn.execute("SELECT id,title,meta FROM records WHERE kind='discovery'")
        for record in records:
            meta = json.loads(record["meta"])
            category = meta.get("category")
            if not category:
                continue
            details = meta.get("discovery") or {}
            names = [record["title"], meta.get("topic")]
            if category == "restaurant":
                names.extend(a["name"] for a in details.get("restaurant", {}).get("aliases", []))
            if category == "festival":
                year = ((details.get("festival") or {}).get("edition") or {}).get("year")
                if year:
                    names.append(f"{record['title']} {year}")
            for name in names:
                if name:
                    key = (category, discovery_art._words(name))
                    found.setdefault(key, set()).add(record["id"])
    return {key: next(iter(keys)) for key, keys in found.items() if len(keys) == 1}


def selection_key(known, category, subject):
    name = discovery_art._words(subject)
    if key := known.get((category, name)):
        return key
    if category == "venue" and (key := known.get(("restaurant", name))):
        return key
    return topic_key(category, subject)


def private_context(home, db, items):
    # Only the local selector receives notebook excerpts or prior engagement.
    guide = ""
    snippets = []
    terms = set(words(" ".join(i["title"] + " " + i["text"] for i in items)).split())
    terms = {w for w in terms if len(w) >= 5}
    root = home / "memory"
    for path in memory.paths(root).values():
        page = memory.parse(root / path)
        if page["title"].casefold() == "discovery preferences":
            guide = page["body"][:5000]
            continue
        text = page["title"] + " " + page["body"][:1000]
        score = len(terms.intersection(words(text).split()))
        if score or path.parts[0] in ("projects", "topics"):
            snippets.append((score, text[:550]))
    recent = [
        {
            "subject": r["meta"]["topic"],
            "category": topic_category(r),
            "state": r["meta"].get("reading", r["meta"]["state"]),
            "date": r["date"],
        }
        for r in db.search("", "discovery", 50, 0, include_hidden=True)
        if r["meta"].get("discovery")
    ]
    return {
        "today": datetime.now(UTC).date().isoformat(),
        "preferences": guide,
        "notes": [text for _, text in sorted(snippets, reverse=True)[:6]],
        "prior": recent,
        "incoming": items,
    }


def select(text, items):
    values = json.loads(text)
    if not isinstance(values, list):
        return
    accepted = set()
    for value in values:
        if len(accepted) == 10:
            return
        try:
            topic = Topic.model_validate(value)
        except ValidationError:
            continue
        if topic.item > len(items):
            continue
        origin = items[topic.item - 1]
        subject = topic.subject
        # A local decision cannot send an arbitrary query, URL, code or notebook text.
        if (
            not re.fullmatch(r"[\w &’'.,:+()–—-]+", subject)
            or not any(c.isalpha() for c in subject)
            or re.search(
                r"\d{5}|[a-zA-Z0-9]{26}|\w\.\w|\d+ .+ (?:road|street|lane|avenue)\b",
                subject,
                re.IGNORECASE,
            )
            or len(subject.split()) > 16
        ):
            continue
        source = origin["title"] + " " + origin["text"]
        # Never promote URL query strings, email handles or speaker identities.
        source = re.sub(r"\S*@\S*|[?#]\S*", "", source)
        name = discovery_art._words(subject)
        if not name or " " + name + " " not in " " + discovery_art._words(source) + " ":
            continue
        if name == discovery_art._words(origin["speaker"]):
            continue
        signature = topic.item, topic.category, name
        if signature in accepted:
            continue
        accepted.add(signature)
        yield topic


class Development(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    date: date
    title: str = Field(min_length=4, max_length=90)
    body: str = Field(min_length=30, max_length=900)
    url: HttpUrl
    references: list[Reference] = Field(default_factory=list, max_length=3)


def development(text, links, since):
    if text in ("NONE", "null"):
        return None
    item = Development.model_validate_json(text)
    if not since < item.date <= datetime.now(UTC).date():
        return None
    observed = {checked_link(link.get("url")) for link in links if isinstance(link, dict)}
    if str(item.url) not in observed or re.search(
        r"(?i)https?://|\]\(|<img\b", item.title + item.body
    ):
        raise ValueError("Unverified update.")
    seen = {str(item.url)}
    sources = []
    for ref in item.references:
        if str(ref.url) in observed - seen:
            sources.append(ref.model_dump(mode="json"))
            seen.add(str(ref.url))
    return {
        "date": item.date.isoformat(),
        "title": item.title,
        "body": item.body,
        "link": str(item.url),
        "sources": sources,
    }


def checked_link(url):
    try:
        return str(discoveries.Finding.public_link(HttpUrl(url)))
    except ValueError:
        return None


def evidence(text, links):
    if text in ("NONE", "null"):
        return None
    entry = Entry.model_validate_json(text)
    observed = {checked_link(link.get("url")) for link in links if isinstance(link, dict)}
    observed.discard(None)
    if str(entry.url) not in observed:
        raise ValueError("Primary source absent from the research activity.")
    pages = {str(entry.url)}
    references = []
    for link in entry.references:
        url = str(link.url)
        if url in observed and url not in pages:
            pages.add(url)
            references.append(link.model_dump(mode="json"))
    images = [
        pic.model_dump(mode="json")
        for pic in entry.images
        if str(pic.source) in pages and str(pic.url) in observed and str(pic.url) not in pages
    ]
    for label in (entry.title, entry.hook, entry.body, entry.publisher, *entry.followUps):
        if not label.strip() or re.search(r"(?i)https?://|\]\(|<img\b", label):
            raise ValueError("Use only checked links.")
    return {
        "kind": "discovery",
        "source": entry.publisher,
        "title": entry.title,
        "body": entry.body,
        "date": stamp(),
        "meta": {
            "link": str(entry.url),
            "hook": entry.hook,
            "state": "new",
            "discovery": {"references": references, "images": images, "followUps": entry.followUps},
        },
    }


def enabled(home):
    cfg = setup.load(home)
    return cfg["complete"] and cfg["background"]


def attach(db, key, origins, row, *, update=None):
    # Owner actions can arrive during research. A dismissal must always win.
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        current = conn.execute(
            "SELECT meta FROM records WHERE id=? AND kind='discovery'", (key,)
        ).fetchone()
        prior = json.loads(current[0]) if current else {}
        if prior.get("state") == "dismissed" or (not current and not row):
            return
        # A second worker finishing the first article must not overwrite the original.
        meta = prior if current else row["meta"]
        old = meta["discovery"].get("origins", [])
        meta["discovery"]["origins"] = list(dict.fromkeys([*old, *origins]))
        if not current:
            conn.execute(
                "INSERT OR REPLACE INTO records VALUES(?,?,?,?,?,?,?)",
                (
                    key,
                    "discovery",
                    row["title"],
                    row["body"],
                    row["date"],
                    row["source"],
                    json.dumps(meta),
                ),
            )
            return
        # Serialize the duplicate check with reader actions and other workers.
        updates = meta.get("updates", [])
        fresh = (
            update
            and meta.get("reading") != "hidden"
            and any(ref not in old for ref in origins)
            and (not updates or updates[0]["date"] < update["date"])
            and all(words(update["body"]) != words(entry["body"]) for entry in updates)
        )
        if fresh:
            meta["updates"] = [update, *updates]
            if meta.get("reading") == "read":
                meta["reading"] = "unread"
        conn.execute(
            "UPDATE records SET meta=?,date=coalesce(?,date) WHERE id=?",
            (json.dumps(meta), stamp() if fresh else None, key),
        )
        # Saved articles should still open the same story, including its current status.
        discoveries.refresh_saved(conn, key, meta)


def current(db, item):
    # Drop queued work after a disconnect, deletion, edit, or block.
    row = db.get(item["id"])
    return (
        row
        and row["kind"] == item["kind"]
        and not row["meta"].get("blocked")
        and (row["kind"] == "mail" or row["body"].startswith(item["body"]))
    )


async def consider(home, db, state):
    if not enabled(home):
        return
    incoming = [
        item
        for item in state["new"]
        if item.get("kind") in ("mail", "message")
        and not item.get("outgoing")
        and not item.get("isDraft")
        and not item.get("self_chat")
        and not item.get("blocked")
        and item.get("id")
        and current(db, item)
    ]
    if not incoming:
        return
    items = [
        {
            "item": i,
            "title": row["title"][:300] if row["kind"] == "mail" else "",
            "speaker": row.get("speaker") or "",
            "text": row["body"][: min(5000, 20000 // len(incoming))],
        }
        for i, row in enumerate(incoming, 1)
    ]
    context = await asyncio.to_thread(private_context, home, db, items)
    topics = await discoveries.generate(
        db,
        "",
        prompts.selection(context),
        lambda text, _: list(select(text, items)),
        local=True,
    )
    selected = {item["id"]: item for item in incoming}
    grouped = {}
    known = known_keys(db) if topics else {}
    for topic in topics:
        key = selection_key(known, topic.category, topic.subject)
        chosen, refs = grouped.setdefault(key, (topic, []))
        refs.append(incoming[topic.item - 1]["id"])
        if topic.changed and not chosen.changed:
            grouped[key] = topic, refs
    for key, (topic, origins) in grouped.items():
        if not enabled(home):
            return
        origins = [ref for ref in origins if current(db, selected[ref])]
        if not origins:
            continue
        old = db.get(key)
        if old and old["meta"]["state"] == "dismissed":
            continue
        row = update = None
        should_check = (
            old
            and topic.changed
            and old["meta"].get("reading") != "hidden"
            and any(ref not in old["meta"]["discovery"]["origins"] for ref in origins)
        )
        if not old or should_check:
            public = {
                "date": datetime.now(UTC).date().isoformat(),
                "category": topic.category,
                "subject": topic.subject,
            }
            try:
                if old:
                    since = datetime.fromisoformat(old["date"]).date()
                    public["after"] = since.isoformat()
                    update = await discoveries.generate(
                        db,
                        topic.subject,
                        prompts.update(public),
                        lambda text, links, since=since: development(text, links, since),
                    )
                else:
                    if topic.category == "book":
                        row = await books.research(db, topic.subject)
                    elif topic.category in ("festival", "film"):
                        module = festivals if topic.category == "festival" else films
                        row = await screen_research.research(db, topic.subject, module)
                    elif topic.category in profile_research.FORMATS:
                        row = await profile_research.research(db, topic.subject, topic.category)
                    elif topic.category == "travel":
                        row = await travel.research(db, topic.subject)
                    elif topic.category == "restaurant":
                        row = await restaurants.research(db, topic.subject)
                    else:
                        row = await guides.research(db, topic.subject, topic.category)
                    if not row:
                        continue
                    actual = row["meta"].get("category", topic.category)
                    if actual != topic.category:
                        key = selection_key(known, actual, topic.subject)
                    if actual == "restaurant":
                        restaurants.prefer_branch(row, [selected[ref]["text"] for ref in origins])
                    row["meta"].update(topic=topic.subject, why=topic.why, priority=topic.priority)
                    if (
                        actual in guides.FORMATS
                        and not row["meta"]["discovery"]["images"]
                        and enabled(home)
                    ):
                        picture = await discovery_art.publisher_art(row, actual)
                        if picture:
                            row["meta"]["discovery"]["images"] = [picture]
            except (ModelError, TimeoutError, OSError) as exc:
                logging.getLogger(__name__).info(
                    "Discovery research incomplete (%s)", type(exc).__name__
                )
                if not old:
                    continue
        origins = [ref for ref in origins if current(db, selected[ref])]
        if origins and enabled(home):
            attach(db, key, origins, row, update=update)
