import json
import logging
from collections.abc import Callable
from datetime import date
from urllib.parse import urlsplit

from pydantic import BaseModel, ConfigDict, Field, HttpUrl, field_validator

from parallax import (
    books,
    festivals,
    films,
    guides,
    magazine,
    models,
    profile_media,
    profile_research,
    restaurants,
    screen_research,
    travel,
)
from parallax.mail import identifier
from parallax.models import Model, Reason, RejectedResponse, Task, routing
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


async def research(db, topic):
    seen = [
        {"title": r["title"], "url": r["meta"]["link"]}
        for r in db.search("", "discovery", 60, 0, include_hidden=True)
    ]

    def parse(text, links):
        if text not in ("NONE", "null"):
            data = json.loads(text)
            if (
                isinstance(data, dict)
                and isinstance(data.get("research"), str)
                and data["research"] in guides.FORMATS
            ):
                return data["research"], None, links
            for module in (festivals, films, *profile_research.FORMATS.values()):
                if isinstance(data, dict) and isinstance(data.get(module.CATEGORY), dict):
                    return module, data[module.CATEGORY], links
            if isinstance(data, dict) and isinstance(data.get("travel"), dict):
                return travel.article(data["travel"], links), data["travel"], links
            if isinstance(data, dict) and "book" in data:
                return books.article(data["book"], links), data["book"], links
            if isinstance(data, dict) and "restaurant" in data:
                return restaurants.article(data["restaurant"], links), data["restaurant"], links
        return candidate(text, topic, links), None, links

    row, subject, links = await generate(db, topic, prompts.manual(topic, seen), parse)
    if isinstance(row, str):
        row = await guides.research(db, topic, row)
    elif row in (films, festivals, *profile_research.FORMATS.values()):
        row = await screen_research.verify(db, row, subject, links)
    if (
        not row
        or db.get(row["id"])
        or any(row["title"].casefold() == x["title"].casefold() for x in seen)
    ):
        return None
    if row["meta"].get("category") == "restaurant":
        from parallax.discovery_context import known_keys, selection_key

        known = known_keys(db)
        if db.get(selection_key(known, "restaurant", row["title"])):
            return None
        restaurants.prefer_branch(row, [topic])
        if subject:
            await restaurants.finish(row, subject, links)
    elif row["meta"].get("category") == "travel":
        await travel.finish(row, subject)
    elif row["meta"].get("category") in ("festival", "film"):
        await screen_research.complete(db, row)
    elif row["meta"].get("category") in profile_research.FORMATS:
        await profile_media.illustrate(row)
    elif subject:
        await books.finish(row, subject, links)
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

    return await models.generate(
        task=task,
        model=Model.studio() if local else Model.codex(routing.defaults(db)["discovery"]),
        input=prompt.input,
        instructions=prompt.instructions,
        base_instructions=TASK if local else RESEARCH,
        web_search=not local,
        structured=local,
        timeout_seconds=200,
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
    keys = json.dumps(origins) if origins is not None else None
    with db.db() as conn:
        rows = conn.execute(
            """SELECT * FROM records r
               WHERE kind='discovery' AND json_extract(meta,'$.state') IS NOT 'dismissed'
               AND (? IS NULL OR EXISTS (
                   SELECT 1 FROM json_each(r.meta,'$.discovery.origins')
                   WHERE value IN (SELECT value FROM json_each(?))
               ))
               ORDER BY date DESC""",
            (keys, keys),
        )
        return {"items": [feed_item(db.unpack(row)) for row in rows]}


def refresh_saved(conn, key, meta):
    if meta.get("state") != "saved":
        return
    saved_id = identifier("saved", key)
    saved = conn.execute(
        "SELECT meta FROM records WHERE kind='saved' AND id=?", (saved_id,)
    ).fetchone()
    if saved:
        fields = json.loads(saved[0])
        fields.update(
            {
                k: meta[k]
                for k in ("discovery", "reading", "updates", "priority", "loved")
                if k in meta
            }
        )
        conn.execute("UPDATE records SET meta=? WHERE id=?", (json.dumps(fields), saved_id))


def respond(db, key, action):
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        record = conn.execute(
            "SELECT * FROM records WHERE id=? AND kind='discovery'", (key,)
        ).fetchone()
        if not record:
            return False
        row = db.unpack(record)
        meta = row["meta"]
        if meta["state"] == "saved" and action == "dismissed":
            return False
        if action in ("love", "unlove"):
            if meta.get("state") == "dismissed" or meta.get("restricted"):
                return False
            meta["loved"] = action == "love"
        elif action in ("read", "unread", "later", "hidden"):
            meta["reading"] = action
        else:
            meta["state"] = action
        conn.execute("UPDATE records SET meta=? WHERE id=?", (json.dumps(meta), key))
        if action == "saved":
            conn.execute(
                "INSERT OR IGNORE INTO records VALUES(?,?,?,?,?,?,?)",
                (
                    identifier("saved", key),
                    "saved",
                    row["title"],
                    row["body"],
                    stamp(),
                    "Saved",
                    json.dumps(
                        {
                            "origin": key,
                            "link": meta["link"],
                            "why": meta.get("why", ""),
                            "publisher": row["source"],
                            **{k: meta[k] for k in ("topic", "hook") if k in meta},
                            "category": feed_item(row)["meta"].get("category"),
                            **({"discovery": meta["discovery"]} if "discovery" in meta else {}),
                        }
                    ),
                ),
            )
        refresh_saved(conn, key, meta)
        return True


def backfill(db, previous, article, category):
    """Refresh public content in place without replaying a save or a new discovery."""
    key = previous["id"]
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        current = conn.execute(
            "SELECT * FROM records WHERE id=? AND kind='discovery'", (key,)
        ).fetchone()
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
        conn.execute(
            "UPDATE records SET title=?, body=?, source=?, meta=? WHERE id=?",
            (article["title"], article["body"], article["source"], json.dumps(meta | content), key),
        )
        saved = conn.execute(
            "SELECT * FROM records WHERE id=? AND kind='saved'", (identifier("saved", key),)
        ).fetchone()
        if saved:
            fields = json.loads(saved["meta"])
            fields.update(content, publisher=article["source"])
            conn.execute(
                "UPDATE records SET title=?, body=?, meta=? WHERE id=?",
                (article["title"], article["body"], json.dumps(fields), saved["id"]),
            )
        return True
