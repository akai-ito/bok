"""Offline examples of the text Bok supplies. No account, database, or model connection."""

from datetime import date

from parallax.prompts import (
    ASSISTANT,
    BACKGROUND,
    QUOTE,
    RESEARCH,
    TASK,
    VOICE,
    Prompt,
    background,
    chat,
    discoveries,
    render,
    sections,
    voice,
)
from parallax.prompts.quotes import ReadingContext, daily_quote


def _account(*, review: bool = False) -> str:
    return render(
        "shared/session.md.j2",
        local_time="2026-05-04T09:00+00:00",
        timezone="UTC",
        full=review,
    )


def _codex(base: str, prompt: Prompt, *extra: str) -> str:
    return sections(
        "Codex · baseInstructions",
        base,
        "Codex · developerInstructions",
        prompt.instructions,
        *extra,
        "Codex · turn input",
        prompt.input,
    )


def preview(example: str) -> str:
    """Use the production builders with fixed fictional records."""
    if example in ("quote", "another", "studio-quote"):
        from parallax.quotes import AUTHOR_WINDOW, MAX_WORDS

        another = example == "another"
        search = example != "studio-quote"
        prompt = daily_quote(
            today=date(2026, 5, 4),
            context=ReadingContext(
                reading_preferences="Short travel diaries and wit.",
                saved=["Tide pools"],
                profile="",
                questions=[],
            ),
            another=another,
            avoid=[
                {
                    "day": "2026-05-04",
                    "text": "A tide pool keeps a little sky.",
                    "author": "A. Reed",
                    "source": "Journal",
                }
            ]
            if another
            else [],
            web_search=search,
            max_words=MAX_WORDS,
            author_window=AUTHOR_WINDOW,
        )
        return _codex(QUOTE, prompt)
    if example == "title":
        return _codex(TASK, chat.title(question="What about Sunday?", answer="Pottery at noon."))
    if example == "chat":
        from parallax import jsx

        prompt = chat.conversation(
            payload={
                "owner_profile": "Call me Sam.",
                "request": "Which ceramics workshops are open on Sunday?",
                "prior": [],
                "sources": [],
            },
            components=jsx.COMPONENTS,
            connected=True,
            draft=False,
            photo_links={},
        )
        return _codex(ASSISTANT, prompt, _account())
    if example == "mail":
        prompt = background.review(
            mail=True,
            owner_preferences={"mail": "Keep receipts."},
            exchange={"subject": "Workshop confirmation", "body": "Sunday at noon."},
            blocked_actions=None,
        )
        return _codex(BACKGROUND, prompt, _account(review=True))
    if example == "book":
        return _codex(RESEARCH, discoveries.book("The Glass Orchard", "2025 illustrated edition"))
    if example == "voice":
        return sections(
            "Codex · baseInstructions",
            VOICE,
            "Codex · developerInstructions",
            voice.tools(connected=True, interactive=True),
            _account(),
            "Realtime · initial developer message",
            voice.conversation(shell=False, interactive=True, has_view=False),
        )
    raise ValueError("Unknown prompt example")
