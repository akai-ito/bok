"""Research instructions stay in this package. Only explicitly selected data becomes input."""

from parallax.prompts import Prompt, json_input, render, sections


def selection(context: dict) -> Prompt:
    """Only local selection receives private context."""
    return Prompt(
        instructions=sections(
            render("discoveries/selection.md"), render("discoveries/categories.md")
        ),
        input=json_input(context),
    )


def update(public: dict) -> Prompt:
    return _research(render("discoveries/update.md"), public)


def _research(instructions: str, public: dict, *, focus: str = "") -> Prompt:
    """A question belongs only to the main pass, never to media or citation checks."""
    question = focus.strip()
    if question:
        public = {**public, "public_question": question}
    return Prompt(
        instructions=sections(
            render("discoveries/evidence.md"),
            instructions,
            render("discoveries/focus.md") if question else None,
        ),
        input=json_input(public),
    )


def _article(instructions: str, public: dict, *, focus: str) -> Prompt:
    return _research(
        sections(render("discoveries/editorial.md"), instructions), public, focus=focus
    )


def manual(topic: str, seen: list[dict]) -> Prompt:
    return _research(
        sections(render("discoveries/categories.md"), render("discoveries/manual.md")),
        {"public_topic": topic, "avoid_these_previous_finds": seen},
    )


def book(topic: str, edition: str | None, *, focus: str = "") -> Prompt:
    return _article(
        render("discoveries/book.md"), {"subject": topic, "edition": edition}, focus=focus
    )


def restaurant(topic: str, pages: list[str], *, focus: str = "") -> Prompt:
    return _article(
        render("discoveries/restaurant.md"),
        {"restaurant": topic, "publicPages": pages},
        focus=focus,
    )


def travel(topic: str, pages: list[str], *, focus: str = "") -> Prompt:
    return _article(
        render("discoveries/travel.md"), {"destination": topic, "publicPages": pages}, focus=focus
    )


def guide(category: str, public: dict, *, focus: str = "") -> Prompt:
    return _article(
        sections(
            render("discoveries/guides/format.md"),
            render(f"discoveries/guides/{category}.md"),
        ),
        public,
        focus=focus,
    )


def profile(category: str, public: dict, *, focus: str = "") -> Prompt:
    return _article(
        sections(
            render("discoveries/profiles/rules.md"), render(f"discoveries/profiles/{category}.md")
        ),
        public,
        focus=focus,
    )


def screen(category: str, public: dict, *, focus: str = "") -> Prompt:
    return _article(
        sections(
            render(f"discoveries/screen/{category}.md"),
            render(
                "discoveries/screen/refresh.md.j2",
                programme="programmeToRecheck" in public,
                film="format" in public,
            ),
        ),
        public,
        focus=focus,
    )


def refresh(public: dict, *, focus: str = "") -> Prompt:
    return _article(render("discoveries/refresh.md"), public, focus=focus)


def citations(topic: str, pages: dict[str, list[str]]) -> Prompt:
    return _research(
        render("discoveries/citations.md"),
        {"subject": topic, "check": pages},
    )


def artwork(public: dict) -> Prompt:
    return _research(render("discoveries/media/artwork.md"), public)


def illustration(*, title: str, category: str, about: str) -> Prompt:
    return _research(
        render("discoveries/media/illustration.md"),
        {"title": title, "category": category, "about": about},
    )


def screen_media(subject: str, works: list[dict]) -> Prompt:
    return _research(
        render("discoveries/media/screen.md"),
        {"subject": subject, "works": works},
    )
