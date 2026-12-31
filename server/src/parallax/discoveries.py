import json
import logging
from collections.abc import Callable
from datetime import date
from typing import get_args
from urllib.parse import urlsplit

from pydantic import BaseModel, ConfigDict, Field, HttpUrl, field_validator

from parallax import (
    books,
    festivals,
    films,
    guides,
    magazine,
    models,
    profile_research,
    restaurants,
    screen_research,
    travel,
)
from parallax.database import discoveries as articles
from parallax.mail import identifier
from parallax.models import Reason, RejectedResponse, Task, preferences
from parallax.prompts import RESEARCH, TASK, Prompt
from parallax.prompts import discoveries as prompts
from parallax.store import stamp


class Brief(BaseModel):
    topic: str = Field(min_length=2, max_length=300)


class Finding(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    title: str = Field(min_length=4, max_length=72)
    hook: str = Field(min_length=8, max_length=115)
    body: str = Field(min_length=40, max_length=1100)
    publisher: str = Field(min_length=2, max_length=80)
    url: HttpUrl
    why: str = Field(min_length=10, max_length=240)

    @field_validator("url")
    @classmethod
    def public_link(cls, url):
        host = url.host or ""
        if (
            url.scheme != "https"
            or "." not in host
            or url.username
            or url.password
            or host.endswith((".local", ".internal", ".localhost", ".ts.net"))
            or host.replace(".", "").isdigit()
            or url.port != 443
        ):
            raise ValueError("Expected a public HTTPS source")
        return url


def candidate(raw, topic, links=()):
    raw = raw.strip()
    if raw in ("NONE", "null"):
        return None
    from parallax.discovery_context import Picture, checked_link

    data = json.loads(raw.removeprefix("```json").removesuffix("```").strip())
    if not isinstance(data, dict):
        raise TypeError("Expected an article")
    images = data.pop("images", [])
    if not isinstance(images, list):
        raise TypeError("Expected a list of pictures")
    item = Finding.model_validate(data)
    observed = {checked_link(link.get("url")) for link in links if isinstance(link, dict)}
    photos = []
    for raw_image in images[:3]:
        image = Picture.model_validate(raw_image)
        if (
            str(image.url) in observed
            and str(image.source) in observed
            and image.url != image.source
        ):
            photos.append(image.model_dump(mode="json"))
    source = urlsplit(str(item.url))
    key = identifier("discovery", source.netloc, source.path.rstrip("/"), source.query)
    return {
        "id": key,
        "kind": "discovery",
        "source": item.publisher,
        "title": item.title,
        "body": item.body,
        "date": stamp(),
        "meta": {
            "hook": item.hook,
            "why": item.why,
            "link": str(item.url),
            "topic": topic,
            "state": "new",
            **(
                {"discovery": {"images": photos, "followUps": [], "origins": [], "references": []}}
                if photos
                else {}
            ),
        },
    }


async def research_subject(db, topic, category):
    """Run just the selected reader, whether the subject came from a request or an exchange."""
    if category == "book":
        return await books.research(db, topic)
    if category in ("festival", "film"):
        module = festivals if category == "festival" else films
        return await screen_research.research(db, topic, module)
    if category in profile_research.FORMATS:
        return await profile_research.research(db, topic, category)
    if category == "travel":
        return await travel.research(db, topic)
    if category == "restaurant":
        return await restaurants.research(db, topic)
    return await guides.research(db, topic, category)


async def research(db, topic):
    from parallax.discovery_context import Category, known_keys, selection_key

    seen = [
        {"title": r["title"], "url": r["meta"]["link"]}
        for r in db.search("", "discovery", 60, 0, include_hidden=True)
    ]

    def parse(text, links):
        if text not in ("NONE", "null"):
            data = json.loads(text)
            if (
                isinstance(data, dict)
                and set(data) == {"research"}
                and data["research"] in get_args(Category)
            ):
                return data["research"]
        return candidate(text, topic, links)

    row = await generate(db, topic, prompts.manual(topic, seen), parse)
    if isinstance(row, str):
        row = await research_subject(db, topic, row)
    if (
        not row
        or db.get(row["id"])
        or any(row["title"].casefold() == x["title"].casefold() for x in seen)
    ):
        return None
    if row["meta"].get("category") == "restaurant":
        known = known_keys(db)
        if db.get(selection_key(known, "restaurant", row["title"])):
            return None
        restaurants.prefer_branch(row, [topic])
    db.put([row], insert_only=True)
    return row


async def generate[T](
    db,
    topic: str,
    prompt: Prompt,
    parse: Callable[[str, list[dict]], T],
    *,
    task: Task = Task.DISCOVERY,
    local: bool = False,
) -> T:
    """Keep private selection on Studio and require public research to use web search."""

    def verify(text: str, evidence: models.Evidence) -> T:
        if not local and not evidence.searched:
            raise RejectedResponse(message="The research turn did not complete a web search.")
        try:
            return parse(text, evidence.links)
        except (TypeError, ValueError) as exc:
            reason = (
                Reason.INVALID_JSON
                if isinstance(exc, json.JSONDecodeError)
                else Reason.INVALID_OUTPUT
            )
            raise RejectedResponse(
                reason, message="The answer could not be verified as a discovery."
            ) from exc

    if local:
        task = Task.DISCOVERY_SELECTION
    options = preferences.resolve(db, task)
    return await models.generate(
        task=task,
        model=options.selected(),
        input=prompt.input,
        instructions=prompt.instructions,
        base_instructions=TASK if local else RESEARCH,
        web_search=options.web_search,
        timeout_seconds=options.timeout_seconds,
        max_attempts=options.max_attempts,
        parse=verify,
        query=topic,
    )


async def worker(home, db, queue):
    """A slow research turn must never delay or post a message to the owner."""
    from parallax.discovery_context import consider

    while True:
        state = await queue.get()
        try:
            await consider(home, db, state)
        except Exception as exc:  # noqa: BLE001 - protect delivery and omit private diagnostics
            logging.getLogger(__name__).warning("Discovery skipped (%s)", type(exc).__name__)
        finally:
            queue.task_done()


def feed_item(item):
    from parallax.discovery_context import topic_category

    if category := topic_category(item):
        item["meta"]["category"] = category
    return item


def shelf(db, origins=None):
    result = _shelf(db, origins)
    if origins is None:
        profile_research.connect(result["items"])
        guides.connect(result["items"])
        today = date.today()
        result["opening"] = magazine.opening(
            result["items"], today, magazine.interest(db.path.parent, result["items"], today)
        )
    return result


def _shelf(db, origins=None):
    with db.db() as conn:
        return {"items": [feed_item(db.unpack(row)) for row in articles.articles(conn, origins)]}


def respond(db, key, action):
    with db.db() as conn:
        return articles.respond(conn, key, action, when=stamp())


def backfill(db, previous, article, category):
    """Refresh public content in place without replaying a save or a new discovery."""
    key = previous["id"]
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        current = conn.execute("SELECT * FROM discovery_items WHERE id=?", (key,)).fetchone()
        if not current:
            return False
        row = db.unpack(current)
        meta = row["meta"]
        prior = meta.get("discovery") or {}
        before = previous["meta"].get("discovery") or {}
        if (
            row["body"] != previous["body"]
            or meta.get("link") != previous["meta"]["link"]
            or meta.get("reading") == "hidden"
            or meta["state"] == "dismissed"
            or meta.get("restricted")
            or meta.get("blocked")
            or meta.get("category") != previous["meta"].get("category")
            or prior.get(meta.get("category")) != before.get(meta.get("category"))
            or prior.get(category) != before.get(category)
            or prior.get("images") != before.get("images")
            or prior.get("references") != before.get("references")
        ):
            return False
        details = article["meta"]["discovery"]
        if prior.get("images") and not details["images"]:
            return False
        content = {
            "hook": article["meta"]["hook"],
            "link": article["meta"]["link"],
            "category": category,
            "discovery": {**details, "origins": prior.get("origins", [])},
        }
        articles.store(conn, article | {"id": key, "date": row["date"], "meta": meta | content})
        return True
