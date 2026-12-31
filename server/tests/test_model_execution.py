import asyncio
from contextlib import aclosing
from http import HTTPStatus

import pytest
from fastapi.testclient import TestClient

from parallax import api, models
from parallax.models import Task, codex, metrics, routing, studio
from parallax.quotes import Passage


def total(metric, **labels):
    return sum(
        sample.value
        for family in metrics.registry.collect()
        for sample in family.samples
        if sample.name == f"bok_model_{metric}" and labels.items() <= sample.labels.items()
    )


async def test_schema_rejection_retries_inside_one_request(monkeypatch):
    calls = []
    labels = {"task": "daily_quote", "model": "test-quote", "provider": "codex"}
    passage = Passage(text="The sun rose.", author="A. Writer", source="Test", reason="An image.")

    async def respond(prompt, model, **options):
        calls.append(options)
        yield {"type": "model", "label": "test-quote"}
        yield {"type": "delta", "text": "{" if len(calls) == 1 else passage.model_dump_json()}
        yield {"type": "usage", "input": 12, "output": 5}

    monkeypatch.setattr(codex, "stream", respond)
    monkeypatch.setattr(metrics, "_models", set())
    result = await models.generate(
        task=Task.DAILY_QUOTE,
        input="Choose",
        response_type=Passage,
        max_attempts=2,
    )
    assert result == passage
    assert len(calls) == 2
    for options in calls:
        assert options["schema"] == Passage.model_json_schema()
        assert options["instructions"] is None
        assert not options["search"] and options["assistant"] is None
    assert total("requests_total", **labels, outcome="success") == 1
    assert total("attempts_total", **labels, outcome="rejected", reason="invalid_json") == 1
    assert total("attempts_total", **labels, outcome="success") == 1
    assert total("tokens_total", **labels, kind="input") == 24
    assert total("tokens_total", **labels, kind="output") == 10


async def test_plain_text_revisions_and_validation_errors(monkeypatch):
    calls = 0

    async def respond(prompt, model, **options):
        nonlocal calls
        calls += 1
        yield {"type": "delta", "text": "First version"}
        yield {"type": "revision"}
        yield {"type": "delta", "text": "Final"}
        yield {"type": "delta", "text": " version"}

    def buggy_validation(text):
        assert text == "Final version"
        raise ValueError("programming error")

    monkeypatch.setattr(codex, "stream", respond)
    args = {"task": Task.CHAT_TITLE, "input": "Title", "max_attempts": 2}
    assert await models.generate(**args) == "Final version"
    with pytest.raises(ValueError, match="programming error"):
        await models.generate(**args, validate=buggy_validation)
    with pytest.raises(ValueError, match="tools"):
        await models.generate(**args, tools=object())
    assert calls == 2


async def test_deadline_closes_provider_without_retry(monkeypatch):
    closed = []

    async def respond(prompt, model, **options):
        try:
            yield {"type": "delta", "text": "Partial"}
            await asyncio.Event().wait()
        finally:
            closed.append(True)

    monkeypatch.setattr(codex, "stream", respond)
    with pytest.raises(models.ModelTimeout):
        await models.generate(
            task=Task.CHAT_TITLE, input="Title", timeout_seconds=0.02, max_attempts=2
        )
    assert closed == [True]


@pytest.mark.parametrize("choice", ["codex", "studio"])
async def test_auto_stream_limits_phone_research_instructions_to_codex(monkeypatch, choice):
    async def route(query, recent, *, timeout_seconds):
        return choice, 1

    async def respond(prompt, model, **options):
        assert options["local"] == (choice == "studio")
        assert options["search"] == (choice == "codex")
        assert model == (studio.LOCAL if choice == "studio" else "example")
        assert options["effort"] == ("off" if choice == "studio" else None)
        assert options["instructions"] == ("Phone.\n\nResearch." if choice == "codex" else "Phone.")
        yield {"type": "usage", "input": 10}
        yield {"type": "delta", "text": "Result"}

    monkeypatch.setattr(studio, "STUDIO", "https://example.invalid")
    monkeypatch.setattr(routing, "route", route)
    monkeypatch.setattr(codex, "stream", respond)
    stream = models.stream(
        task=Task.CHAT,
        input="Question",
        model=models.Model(provider=models.Provider.AUTO, name="example"),
        web_search=True,
        instructions="Phone.",
        web_instructions=" Research.",
    )
    assert [event["type"] async for event in stream] == ["tool", "tool", "delta"]


async def test_stopping_stream_records_cancellation(monkeypatch):
    async def respond(prompt, model, **options):
        yield {"type": "model", "label": "test-stop"}
        yield {"type": "delta", "text": "Partial"}

    monkeypatch.setattr(codex, "stream", respond)
    monkeypatch.setattr(metrics, "_models", set())
    async with aclosing(models.stream(task=Task.CHAT, input="Question")) as events:
        assert (await anext(events))["label"] == "test-stop"
    assert total("requests_total", model="test-stop", outcome="cancelled") == 1
    assert total("attempts_total", model="test-stop", outcome="cancelled") == 1


@pytest.mark.parametrize(
    ("error", "status", "attempts"),
    [
        (TimeoutError, HTTPStatus.GATEWAY_TIMEOUT, 1),
        (OSError, HTTPStatus.SERVICE_UNAVAILABLE, 1),
        (None, HTTPStatus.BAD_GATEWAY, 2),
    ],
)
def test_quote_failures_are_safe_at_http_boundary(
    tmp_path, fake_model, error, status, attempts, onboarded
):
    calls = 0

    async def respond(mode, question, prompt, **options):
        nonlocal calls
        calls += 1
        if error:
            raise error("private detail")
        yield {"type": "delta", "text": "private detail"}

    fake_model(respond)
    app = api.make_app(tmp_path, "x" * 40)
    with TestClient(app, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        response = client.get("/v1/quote")
        assert response.status_code == status
        assert "private detail" not in response.text
        assert calls == attempts
