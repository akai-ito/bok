"""Realtime speech and delegated work receive separate instructions."""

from parallax.prompts import VOICE, render, sections


def conversation(*, interactive: bool, shell: bool, has_view: bool) -> str:
    # Realtime runs without the thread's startup context.
    return sections(
        VOICE,
        render("voice/start.md"),
        render("voice/environment.md.j2", shell=shell, has_view=interactive and has_view),
        render("voice/interactive.md") if interactive else None,
    )


def tools(*, connected: bool, interactive: bool) -> str:
    return sections(
        render("voice/tools.md"),
        render("shared/research.md"),
        render("shared/notebook.md") if connected else None,
        render("shared/accounts.md") if connected else None,
        render("shared/records.md") if connected else None,
        render("voice/view-tools.md") if interactive else None,
    )


def view(components: dict) -> str:
    return sections(
        render("interactive/voice.md"), render("interactive/jsx.md.j2", components=components)
    )
