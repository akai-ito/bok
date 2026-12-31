"""Protocol-level checks use synthetic context and never ask a model to answer."""

import json

import pytest
from jinja2 import TemplateNotFound, UndefinedError

from parallax import prompts


def test_missing_setting_or_unknown_template_fails_closed():
    with pytest.raises(UndefinedError):
        prompts.render("shared/account.md.j2", background=False, draft=False)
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
