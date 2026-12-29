"""One quiet vocabulary batch per local day, independent of the phone and mail queues."""

import asyncio
import json
import logging
from datetime import datetime, timedelta
from functools import partial
from itertools import zip_longest
from time import time
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from pydantic import Field

from . import practice, routing, setup

TARGET = 10
CALLS = 4
# Keep recent, anonymous exercises. Never persist the excerpts sent to Studio.
DAYS = 3
STARTERS = ("afterthought", "deviation", "le mot juste")
PROMPT = (
    """Act as a personal editor for a fluent, articulate English speaker.
Teach precise, reusable English at an advanced level. They want the right word for a nuanced idea.
Infer useful expressions from what the speaker is trying to say. Do not simply copy terms already
in a source. Prefer a distinction they can use again in writing or conversation. Good difficulty
examples include juxtapose versus conflate, tentative versus provisional, or corroborate versus
verify. These are examples of level only. Choose your own terms grounded in the supplied items.
Reject basic words, function words, familiar prepositions, literal product labels and beginner
phrases like 'next to', 'one way', 'up to' or 'send it over'. Do not choose ornate synonyms for
simple things. Even a short question can suggest a precise concept the user is reaching for.
Use the exact expression as a separate word or phrase in the example, without inflecting it.
The example should make the answer distinguishable from the two alternatives. Make the definition
sufficient to recall the word without including the word itself. Use varied topics and natural speech.
Return only JSON of the form {"cards": [exercise, ...]} with up to count exercises. Use different
items for each. Mix useful verbs, everyday phrases and precise distinctions. Each must follow
directly from its own item. Never force a tenuous match. Return {"cards": []} if none are useful.
"""
    + practice.GUIDE
)


class Switch(practice.Plain):
    enabled: bool = Field(strict=True)


class Batch(practice.Plain):
    cards: list[object]


def enabled(conn):
    row = conn.execute("SELECT value FROM preferences WHERE key='practice.enabled'").fetchone()
    return not row or row[0] == "1"


def today(db):
    cfg = setup.load(db.path.parent)
    if cfg["complete"] and cfg["background"] and routing.STUDIO:
        return datetime.now(ZoneInfo(cfg["timezone"])).date()


def read(conn, day):
    row = conn.execute("SELECT value FROM preferences WHERE key='practice.batch'").fetchone()
    state = json.loads(row[0]) if row else {}
    if day and state.get("day") != day.isoformat():
        cutoff = (day - timedelta(days=DAYS - 1)).isoformat()
        state = {
            "status": "waiting",
            "recent": state.get("recent", []),
            "suggestions": [
                x for x in state.get("suggestions", []) if cutoff <= x["day"] < day.isoformat()
            ],
        }
    return state


def save(conn, state):
    conn.execute(
        "INSERT OR REPLACE INTO preferences VALUES('practice.batch',?)", (json.dumps(state),)
    )


def overview(db, change=None):
    day = today(db)
    with db.db() as conn:
        if change is not None:
            conn.execute(
                "INSERT OR REPLACE INTO preferences VALUES('practice.enabled',?)",
                ("1" if change else "0",),
            )
        on = enabled(conn)
        if not on and change is False and day:
            state = read(conn, day)
            if state["status"] == "preparing":
                # A response already in flight must stay discarded even if re-enabled.
                state["status"] = "waiting"
                state.pop("started")
                save(conn, state)
        if not on or not day:
            return {"enabled": on, "day": None, "status": "disabled", "suggestions": []}
        state = read(conn, day)
    return {
        "enabled": on,
        "day": state.get("day"),
        "status": state["status"],
        "suggestions": state["suggestions"],
    }


def install(app, db):
    @app.get("/v1/practice/suggestions")
    def suggestions():
        return overview(db)

    @app.post("/v1/practice/suggestions")
    def automatic(change: Switch):
        return overview(db, change.enabled)


def excerpts(db):
    # Interleave so one busy source cannot crowd out the other.
    groups = [
        practice.material(db, practice.Thought(sources=[source]), limit=12)
        for source in ("questions", "reading")
    ]
    unique = {}
    for pair in zip_longest(*groups):
        for item in pair:
            if item:
                unique.setdefault(item["text"].casefold(), item)
    return list(unique.values())


def parse(raw, items, avoid, count):
    candidates = Batch.model_validate_json(raw).cards
    used = set()
    seen = {" ".join(word.casefold().split()) for word in avoid}
    result = []
    for candidate in candidates[:12]:
        try:
            word = practice.Expression.model_validate(candidate)
        except ValueError:
            continue
        key = " ".join(word.phrase.casefold().split())
        if (
            word.item >= len(items)
            or word.item in used
            or key in seen
            or practice.PRIVATE.search(word.model_dump_json())
        ):
            continue
        used.add(word.item)
        seen.add(key)
        result.append(
            {"card": word.model_dump(exclude={"item"}), "source": items[word.item]["source"]}
        )
        if len(result) == count:
            break
    if candidates and not result:
        raise ValueError("No usable exercises returned.")
    return result


def publish(db, state):
    day = today(db)
    if not day or day.isoformat() != state["day"]:
        return False
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        if not enabled(conn) or read(conn, day).get("started") != state["started"]:
            return False
        save(conn, state)
        return True


async def prepare(db, runner):
    day = today(db)
    if not day:
        return
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        if not enabled(conn):
            return
        state = read(conn, day)
        # A cancelled or interrupted request may have spent its allowance already.
        status = state["status"]
        age = time() - state.get("started", 0)
        if status == "ready" or (status == "preparing" and age < 300):
            return
        if status in ("error", "empty") and (state.get("calls") or age < 3600):
            return
        calls = state.get("calls", 0)
        if calls >= CALLS:
            if status in ("preparing", "waiting"):
                saved = any(c["day"] == state["day"] for c in state["suggestions"])
                state["status"] = "ready" if saved else "error"
                save(conn, state)
            return
        state.update(day=day.isoformat(), status="preparing", started=time())
        save(conn, state)

    items = await asyncio.to_thread(excerpts, db)
    cards = state["suggestions"]
    added = sum(c["day"] == state["day"] for c in cards)
    avoid = [*STARTERS, *state["recent"]]
    failed = False
    # Reserve calls before inference, without holding a database transaction during generation.
    for i in range(calls, CALLS):
        group = items[i * 6 : i * 6 + 6]
        if not group or added >= TARGET:
            break
        state["calls"] = i + 1
        if not publish(db, state):
            return
        count = min(4, TARGET - added, len(group))
        try:
            batch = await practice.coach(
                db,
                partial(runner, effort="off"),
                PROMPT,
                {
                    "count": count,
                    "avoid": avoid,
                    "items": [dict(item=j, **x) for j, x in enumerate(group)],
                },
                partial(parse, items=group, avoid=avoid, count=count),
            )
        except HTTPException:
            failed = True
            continue
        cards[added:added] = [dict(day=state["day"], **c) for c in batch]
        added += len(batch)
        avoid.extend(c["card"]["phrase"].casefold() for c in batch)
        state["recent"] = avoid[len(STARTERS) :][-100:]
        if not publish(db, state):
            return
    state["status"] = "ready" if added else "error" if failed else "empty"
    publish(db, state)


async def worker(db):
    while True:
        try:
            await prepare(db, routing.run)
        except Exception as exc:  # noqa: BLE001 - keep mail independent and omit private input
            logging.getLogger(__name__).warning("Vocabulary batch paused (%s)", type(exc).__name__)
        await asyncio.sleep(60)
