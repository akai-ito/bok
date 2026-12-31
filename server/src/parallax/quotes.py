"""One personal reading per local day, with an explicit request for another."""

import asyncio
import json
from datetime import date, datetime
from enum import StrEnum
from http import HTTPStatus
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from parallax import memory, models, personal, setup
from parallax.models import Model, Provider, RejectedResponse, Task, routing
from parallax.prompts import TASK
from parallax.prompts.quotes import ReadingContext, daily_quote

HISTORY_LIMIT = 30
AUTHOR_WINDOW = 7
MAX_WORDS = 24
SELECTION_TIMEOUT_SECONDS = 80


class QuoteRejection(StrEnum):
    REPEATED_AUTHOR = "repeated_author"
    REPEATED_PASSAGE = "repeated_passage"
    OVERLONG = "overlong"


class Passage(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    text: str = Field(min_length=4, max_length=180)
    author: str = Field(min_length=1, max_length=80)
    source: str = Field(min_length=2, max_length=150)
    reason: str = Field(min_length=4, max_length=250)


class DailyQuote(Passage):
    day: date


def reading_context(db) -> ReadingContext:
    root = db.path.parent / "memory"
    guide = root / "topics" / "daily-reading.md"
    taste = ""
    if guide.is_file() and not root.is_symlink() and guide.resolve().is_relative_to(root.resolve()):
        taste = memory.parse(guide)["body"][:2600]
    with db.db() as conn:
        # One opening question per chat keeps a long follow-up chain from defining taste.
        recent = (
            []
            if taste
            else [
                r[0][:280]
                for r in conn.execute(
                    """SELECT question FROM turns JOIN chats ON chats.id=turns.thread
                WHERE chats.archived=0 AND json_extract(result,'$.status')='complete'
                AND coalesce(json_extract(result,'$.update'),0)=0
                AND turns.rowid=(SELECT min(other.rowid) FROM turns other
                    WHERE other.thread=turns.thread)
                ORDER BY date DESC LIMIT 4"""
                )
            ]
        )
        saved = [
            r[0][:130]
            for r in conn.execute(
                "SELECT title FROM records WHERE kind='saved' ORDER BY date DESC LIMIT 6"
            )
        ]
    return ReadingContext(
        reading_preferences=taste,
        questions=recent,
        saved=saved,
        profile="" if taste else personal.notes(db).profile[:1800],
    )


def wording(text):
    return "".join(c for c in text.casefold() if c.isalnum())


def recent_quotes(db) -> list[DailyQuote]:
    with db.db() as conn:
        row = conn.execute("SELECT value FROM preferences WHERE key='daily.quotes'").fetchone()
    return [DailyQuote.model_validate(item) for item in json.loads(row[0])] if row else []


def save_quote(db, quote: DailyQuote, history: list[DailyQuote]) -> None:
    retained = [quote, *history[: HISTORY_LIMIT - 1]]
    with db.db() as conn:
        conn.execute(
            "INSERT OR REPLACE INTO preferences(key, value) VALUES('daily.quotes', ?)",
            (json.dumps([item.model_dump(mode="json") for item in retained]),),
        )


async def choose(db, *, model: Model, today: date, history: list[DailyQuote]) -> DailyQuote:
    def validate(candidate: Passage) -> None:
        if len(candidate.text.split()) > MAX_WORDS:
            raise RejectedResponse(QuoteRejection.OVERLONG)
        if any(wording(item.text) == wording(candidate.text) for item in history):
            raise RejectedResponse(QuoteRejection.REPEATED_PASSAGE)
        if any(
            wording(item.author) == wording(candidate.author) for item in history[:AUTHOR_WINDOW]
        ):
            raise RejectedResponse(QuoteRejection.REPEATED_AUTHOR)

    web_search = model.provider == Provider.CODEX
    prompt = daily_quote(
        today=today,
        context=reading_context(db),
        another=bool(history and history[0].day == today),
        avoid=[{"text": item.text, "author": item.author} for item in history],
        web_search=web_search,
        max_words=MAX_WORDS,
        author_window=AUTHOR_WINDOW,
    )
    passage = await models.generate(
        task=Task.DAILY_QUOTE,
        model=model,
        base_instructions=TASK,
        instructions=prompt.instructions,
        input=prompt.input,
        response_type=Passage,
        validate=validate,
        web_search=web_search,
        max_attempts=2,
        timeout_seconds=SELECTION_TIMEOUT_SECONDS,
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
            history = recent_quotes(db)
            if not replace and history and history[0].day == today:
                return history[0]
            quote = await choose(
                db,
                model=routing.selected(settings["chat_model"], routing.defaults(db)["chat"]),
                today=today,
                history=history,
            )
            save_quote(db, quote, history)
            return quote

    @app.get("/v1/quote")
    async def today():
        return await reading(replace=False)

    @app.post("/v1/quote")
    async def another():
        return await reading(replace=True)
