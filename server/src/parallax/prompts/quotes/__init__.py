"""The instructions depend on the kind of request. Only the input contains private text."""

from dataclasses import dataclass
from datetime import date

from parallax.prompts import Prompt, render


@dataclass(frozen=True, kw_only=True)
class ReadingContext:
    reading_preferences: str
    profile: str
    questions: list[str]
    saved: list[str]


def daily_quote(
    *,
    today: date,
    context: ReadingContext,
    another: bool,
    avoid: list[dict[str, str]],
    web_search: bool,
    max_words: int,
    author_window: int,
) -> Prompt:
    return Prompt(
        instructions=render(
            "quotes/instructions.md.j2",
            another=another,
            web_search=web_search,
            max_words=max_words,
            author_window=author_window,
        ),
        input=render(
            "quotes/input.md.j2",
            today=today.isoformat(),
            reading_preferences=context.reading_preferences,
            profile=context.profile,
            questions=context.questions,
            saved=context.saved,
            avoid=avoid,
        ),
    )
