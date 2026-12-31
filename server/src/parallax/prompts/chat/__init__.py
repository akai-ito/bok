"""Build a chat or title without giving the instruction templates access to the conversation."""

from parallax.prompts import Prompt, json_input, render, sections


def conversation(
    *,
    payload: dict,
    draft: bool,
    connected: bool,
    components: dict | None,
    photo_links: dict[str, list[str]],
) -> Prompt:
    if draft:
        instructions = render("chat/draft.md")
    else:
        native = components is not None
        instructions = sections(
            render("chat/conversation.md"),
            render("shared/research.md"),
            render("shared/notebook.md") if connected else None,
            render("shared/accounts.md") if connected else None,
            render("interactive/visual.md") if native else render("chat/plain.md"),
            render("chat/progress.md"),
            render("shared/records.md") if connected else None,
            render("chat/links.md"),
            render("interactive/answer.md") if native else None,
            render("interactive/jsx.md.j2", components=components) if native else None,
        )
    instructions = sections(
        instructions,
        render("chat/uploads.md") if payload.get("uploads") else None,
        render("chat/photos.md") if photo_links else None,
    )
    data = payload | {"photo_links": photo_links} if photo_links else payload
    return Prompt(instructions=instructions, input=json_input(data))


def title(*, question: str, answer: str) -> Prompt:
    return Prompt(
        instructions=render("chat/title.md"),
        input=json_input({"question": question[:800], "answer": answer[:1600]}),
    )
