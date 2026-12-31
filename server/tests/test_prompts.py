"""Protocol-level checks use synthetic context and never ask a model to answer."""

import json

import pytest
from jinja2 import TemplateNotFound, UndefinedError

from parallax import prompts


def test_missing_setting_or_unknown_template_fails_closed():
    with pytest.raises(UndefinedError):
        prompts.render("shared/session.md.j2", full=False)
    with pytest.raises(TemplateNotFound):
        prompts.render("../outside.md")
    with pytest.raises(TemplateNotFound):
        prompts.render("missing.md.j2")
    with pytest.raises(ValueError):
        prompts.render("shared/boundaries.md", unused=True)


def test_each_base_has_one_set_of_shared_boundaries():
    boundaries = prompts.render("shared/boundaries.md")
    for base in (
        prompts.TASK,
        prompts.QUOTE,
        prompts.RESEARCH,
        prompts.ASSISTANT,
        prompts.VOICE,
        prompts.BACKGROUND,
    ):
        assert base.count(boundaries) == 1
        assert base.count(prompts.render("shared/requirements.md")) == 1
        assert "phone screen" not in base
        assert "Markdown links" not in base


def test_json_values_remain_data_and_are_not_logged_by_repr():
    data = {"quote": "L’été", "value": "{{ 42 }}", "names": ["a", "b"]}
    prompt = prompts.Prompt(instructions="Pick one", input=prompts.json_input(data))
    assert json.loads(prompt.input) == data
    assert "L’été" in prompt.input
    assert prompt.input not in repr(prompt)


@pytest.mark.parametrize("connected", [True, False])
@pytest.mark.parametrize("native", [True, False])
def test_chat_matches_available_tools_without_using_the_question_as_a_switch(connected, native):
    from parallax.prompts import chat

    def ask(question):
        return chat.conversation(
            payload={"request": question},
            draft=False,
            connected=connected,
            components={"Layout": ["Col"]} if native else None,
            photo_links={},
        )

    result = ask("Is this in Markdown?")
    text = result.instructions
    assert text == ask("Show the costs.").instructions
    assert json.loads(result.input)["request"] == "Is this in Markdown?"
    assert ("write_page" in text) == connected
    assert ("search_sources" in text) == connected
    assert ("check the notebook before guessing or asking" in text) == connected
    assert ("check the calendar across the relevant dates" in text) == connected
    assert "requests for real options, not just ideas" in text
    assert "Answer directly when the supplied material is enough." in text
    assert ("bok-update" in text) == native
    assert ("Layout — Col" in text) == native
    assert "inspect_file" not in text
    assert "maps.apple.com" in text


def test_draft_does_not_get_conversation_research_instructions():
    from parallax.prompts import chat

    result = chat.conversation(
        payload={"request": "Write a short thank-you."},
        draft=True,
        connected=True,
        components=None,
        photo_links={},
    )
    assert result.instructions == prompts.render("chat/draft.md")


def test_research_keeps_reader_instructions_out_of_selection_and_media():
    from typing import get_args

    from parallax.discovery_context import Category
    from parallax.prompts import discoveries

    private = discoveries.selection({"notes": ["Personal clue"]})
    public = discoveries.manual("Public subject", [])
    book = discoveries.book("Public subject", None)
    media = discoveries.artwork({"subject": "Public subject"})
    assert "Personal clue" in private.input
    assert all(
        "Personal clue" not in part
        for part in (public.input, public.instructions, book.input, media.input)
    )
    for kind in get_args(Category):
        assert f"`{kind}`" in private.instructions and f"`{kind}`" in public.instructions
    for prompt in (private, public, book, media):
        assert (prompts.render("discoveries/editorial.md") in prompt.instructions) == (
            prompt is book
        )
        assert (prompts.render("discoveries/book.md") in prompt.instructions) == (prompt is book)
        assert prompt.instructions.count(prompts.render("discoveries/evidence.md")) == (
            prompt is not private
        )
