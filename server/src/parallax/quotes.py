"""One personal reading per local day, with an explicit request for another."""

import asyncio
import re
from datetime import date, datetime
from enum import StrEnum
from http import HTTPStatus
from zoneinfo import ZoneInfo

from fastapi import HTTPException

from parallax import memory, models, personal, setup
from parallax.models import RejectedResponse, Task, preferences
from parallax.prompts import QUOTE
from parallax.prompts.quotes import ReadingContext, daily_quote

from .database import quotes as selections
from .database.quotes import DailyQuote, Passage

HISTORY_LIMIT = 30
AUTHOR_WINDOW = 7
MAX_WORDS = 24


class QuoteRejection(StrEnum):
    REPEATED_AUTHOR = "repeated_author"
    REPEATED_PASSAGE = "repeated_passage"
    OVERLONG = "overlong"


def reading_context(db) -> ReadingContext:
    root = db.path.parent / "memory"
    guide = root / "topics" / "daily-reading.md"
    taste = ""
    if guide.is_file() and not root.is_symlink() and guide.resolve().is_relative_to(root.resolve()):
        taste = memory.parse(guide)["body"][:2600]
    recent = [] if taste else selections.opening_questions(db, limit=4)
    saved = selections.recent_saves(db, limit=6)
    return ReadingContext(
        reading_preferences=taste,
        questions=recent,
        saved=saved,
        profile="" if taste else personal.notes(db).profile[:1800],
    )


def wording(text):
    return "".join(c for c in text.casefold() if c.isalnum())


async def choose(db, *, today: date, history: list[DailyQuote]) -> DailyQuote:
    def validate(candidate: Passage) -> None:
        if len(candidate.text.split()) > MAX_WORDS:
            raise RejectedResponse(QuoteRejection.OVERLONG)
        if any(wording(item.text) == wording(candidate.text) for item in history):
            raise RejectedResponse(QuoteRejection.REPEATED_PASSAGE)
        if any(
            wording(item.author) == wording(candidate.author) for item in history[:AUTHOR_WINDOW]
        ):
            raise RejectedResponse(QuoteRejection.REPEATED_AUTHOR)

    options = preferences.resolve(db, Task.DAILY_QUOTE)
    prompt = daily_quote(
        today=today,
        context=reading_context(db),
        another=bool(history and history[0].day == today),
        avoid=[
            {
                "day": item.day.isoformat(),
                "text": item.text,
                "author": item.author,
                # Show the recent mix of works without replaying links or commentary.
                "source": re.sub(r"\[([^]]+)\]\(https?://\S+\)", r"\1", item.source),
            }
            for item in history
        ],
        web_search=options.web_search,
        max_words=MAX_WORDS,
        author_window=AUTHOR_WINDOW,
    )
    passage = await models.generate(
        task=Task.DAILY_QUOTE,
        model=options.selected(),
        base_instructions=QUOTE,
        instructions=prompt.instructions,
        input=prompt.input,
        response_type=Passage,
        validate=validate,
        web_search=options.web_search,
        max_attempts=options.max_attempts,
        timeout_seconds=options.timeout_seconds,
    )
    return DailyQuote(day=today, **passage.model_dump())


def install(app, home, db):
    lock = asyncio.Lock()

    async def reading(*, replace: bool) -> DailyQuote:
        async with lock:
            settings = setup.load(home)
            if not settings["complete"]:
                raise HTTPException(
                    HTTPStatus.CONFLICT, "Finish setup before choosing a quotation."
                )
            today = datetime.now(ZoneInfo(settings["timezone"])).date()
            history = selections.recent(db, limit=HISTORY_LIMIT)
            if not replace and history and history[0].day == today:
                return history[0]
            quote = await choose(
                db,
                today=today,
                history=history,
            )
            selections.add(db, quote)
            return quote

    @app.get("/v1/quote")
    async def today():
        return await reading(replace=False)

    @app.post("/v1/quote")
    async def another():
        return await reading(replace=True)
