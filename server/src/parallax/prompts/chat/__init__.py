"""Build a chat or title without giving the instruction templates access to the conversation."""

from parallax.prompts import Prompt, json_input, render, sections


def conversation(
    *,
    payload: dict,
    draft: bool,
    components: dict | None,
    photo_links: dict[str, list[str]],
) -> Prompt:
    instructions = (
        render("interactive/chat.md.j2", components=components)
        if components is not None
        else render("chat/plain.md.j2", draft=draft)
    )
    files = payload.get("uploads", [])
    if files or photo_links:
        instructions = sections(
            instructions,
            render(
                "chat/uploads.md.j2",
                inspect=bool(files),
                current_photos="current" in photo_links,
                prior_photos="prior" in photo_links,
            ),
        )
    data = payload | {"photo_links": photo_links} if photo_links else payload
    return Prompt(instructions=instructions, input=json_input(data))


def title(*, question: str, answer: str) -> Prompt:
    return Prompt(
        instructions=render("chat/title.md"),
        input=json_input({"question": question[:800], "answer": answer[:1600]}),
    )
