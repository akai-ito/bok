"""Synthetic Studio and Codex streams. No live model, web or account calls."""

import asyncio
import json
from contextlib import asynccontextmanager
from unittest.mock import AsyncMock

import pytest
from fastapi.testclient import TestClient

from parallax import agent, api, models, public_search
from parallax import prompts as templates
from parallax.discovery_context import topic_key
from parallax.models import Model, Provider, Task, metrics, preferences, routing
from parallax.models import codex as hosted
from parallax.models import studio as local
from parallax.models.codex import stream as codex_stream
from parallax.store import Store

TOPIC = "Paper Wheels"
QUESTION = "What changed between editions?"
QUERY = TOPIC + " editions"
LINK = "https://press.example.org/book"
PUBLIC = f"Added illustrations. [Publisher]({LINK})"


def discovery():
    return {
        "kind": "discovery",
        "id": topic_key("book", TOPIC),
        "body": "Local body",
        "meta": {
            "discovery": {"origins": ["unshared-source"]},
            "topic": TOPIC,
            "link": LINK,
            "why": "Private note",
        },
    }


def studio(monkeypatch, *messages):
    """Run the real shared harness, scripting only Studio RPC and hosted evidence."""
    requests = []
    search = hosted.stream

    def dispatch(*args, **kwargs):
        return (codex_stream if kwargs["local"] else search)(*args, **kwargs)

    @asynccontextmanager
    async def server(*, local, workspace):
        assert local and workspace is None
        replies = asyncio.Queue()

        async def rpc(number, method, params):
            assert method == "thread/start"
            assert params["config"]["web_search"] == "disabled"
            assert params["modelProvider"] == "bok_studio"
            requests.append(params)
            return {
                "model": params["model"],
                "modelProvider": "bok_studio",
                "thread": {"id": "thread"},
            }

        async def send(packet):
            if packet.get("method") == "turn/start":
                requests[0]["turn"] = packet["params"]
            else:
                replies.put_nowait(packet["result"])

        async def events():
            for i, message in enumerate(messages):
                if "content" in message:
                    yield {
                        "method": "item/agentMessage/delta",
                        "params": {"itemId": "answer", "delta": message["content"]},
                    }
                    continue
                key = f"step{i}"
                item = {
                    "type": "dynamicToolCall",
                    "id": key,
                    "tool": "web_search",
                    "arguments": message,
                }
                yield {"method": "item/started", "params": {"item": item}}
                yield {
                    "method": "item/tool/call",
                    "id": i,
                    "params": {"tool": "web_search", "callId": key, "arguments": message},
                }
                requests.append(await asyncio.wait_for(replies.get(), 2))
                yield {"method": "item/completed", "params": {"item": item}}
            yield {"method": "turn/completed", "params": {"turn": {"status": "completed"}}}

        yield ".", rpc, send, events

    monkeypatch.setattr(local, "STUDIO", "https://studio.example.org")
    monkeypatch.setattr(
        local,
        "studio_model",
        AsyncMock(return_value={"id": local.LOCAL, "efforts": ["off"], "standard": "off"}),
    )
    monkeypatch.setattr(hosted, "stream", dispatch)
    monkeypatch.setattr(hosted, "app_server", server)
    return requests


def request(query=QUERY):
    return {"query": query}


def test_attached_discovery_reaches_tool_and_cited_answer_reopens(tmp_path, monkeypatch, onboarded):
    row = discovery() | {"title": "Book comparison", "source": "Press", "date": "2026-01-01"}
    requests = []

    async def codex(question, model, **kwargs):
        assert model == routing.DEFAULT_MODEL
        requests.append(question)
        yield {"type": "tool", "label": "Web search", "state": "finished", "ref": "lookup"}
        yield {"type": "delta", "text": PUBLIC}

    monkeypatch.setattr(hosted, "stream", codex)
    studio(monkeypatch, request(), {"content": PUBLIC})
    key = "k" * 40
    monkeypatch.setattr("parallax.chat.name_chat", AsyncMock())
    app = api.make_app(tmp_path, key)
    app.state.store.put([row])
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as client:
        stream = client.post(
            "/v1/chat", json={"mode": "studio", "question": QUESTION, "attach": [row["id"]]}
        )
        events = [json.loads(line) for line in stream.text.splitlines()]
        assert requests == [json.dumps(QUERY)]
        assert events[-1]["type"] == "done"
        saved = client.get("/v1/threads/" + events[0]["thread"]).json()[0]["result"]
        assert saved["model"] == local.LOCAL
        assert saved["citations"] == [{"title": "Publisher", "url": LINK}]
        assert saved["tools"][0]["queries"] == [QUERY]


async def test_only_public_query_reaches_an_isolated_web_turn(tmp_path, monkeypatch):
    owner = agent.Assistant(tmp_path, Store(tmp_path), "turn")
    row = discovery()
    owner.attach_discovery(row)
    preferences.save(
        owner.db,
        Task.PUBLIC_LOOKUP,
        preferences.Overrides(model="configured", reasoning="low", timeout_seconds=25),
    )
    prompts = []

    async def codex(question, model, **kwargs):
        assert model == "configured" and kwargs["search"] and kwargs["effort"] == "low"
        assert kwargs["base_instructions"] == templates.RESEARCH
        assert kwargs["instructions"] == templates.render("search/lookup.md")
        assert kwargs["assistant"] is None and kwargs["steering"] is None
        prompts.append(question)
        yield {"type": "model", "label": model}
        yield {"type": "title", "label": "Nested title"}
        operation = {"type": "tool", "label": "Web search", "ref": "op"}
        yield dict(operation, state="started")
        yield dict(operation, state="finished", queries=[QUERY], links=[{"url": LINK}])
        yield {"type": "usage", "input": 8, "output": 4, "cached": 0}
        yield {"type": "delta", "text": "Discard"}
        yield {"type": "revision"}
        yield {"type": "delta", "text": PUBLIC}

    monkeypatch.setattr(hosted, "stream", codex)

    def token_count(task):
        return sum(
            sample.value
            for family in metrics.registry.collect()
            for sample in family.samples
            if sample.name == "bok_model_tokens_total"
            and sample.labels["task"] == task
            and sample.labels["kind"] == "input"
        )

    before = token_count("public_lookup")
    requests = studio(monkeypatch, request(), {"content": "Studio answer"})
    events = [
        event
        async for event in models.stream(
            task=Task.CHAT,
            query=QUESTION,
            input=json.dumps(row),
            base_instructions=templates.ASSISTANT,
            instructions="Use short sentences.",
            model=Model.studio(),
            web_search=True,
            tools=owner,
            recent=[{"user": "Private note"}],
        )
    ]
    thread = requests[0]
    assert thread["baseInstructions"] == templates.ASSISTANT
    developer = thread["developerInstructions"]
    assert developer.startswith("Use short sentences.")
    assert developer.endswith(templates.render("search/studio.md"))
    assert "Private note" not in developer
    assert thread["turn"]["input"][0]["text"] == json.dumps(row)
    assert prompts == [json.dumps(QUERY)]
    assert token_count("public_lookup") - before == 8
    assert all(event["type"] != "usage" for event in events)
    tool = next(t for t in thread["dynamicTools"] if t["name"] == "web_search")
    assert TOPIC in tool["description"] and "Private note" not in tool["description"]
    assert tool["inputSchema"]["required"] == ["query"]
    assert requests[1]["success"]
    assert json.loads(requests[1]["contentItems"][0]["text"]) == {"evidence": PUBLIC}
    assert [e["label"] for e in events if e["type"] == "model"] == [local.LOCAL]
    assert [e["text"] for e in events if e["type"] == "delta"] == ["Studio answer"]
    assert not any(e["type"] in {"title", "revision", "lookup_result"} for e in events)
    steps = [e for e in events if e["type"] == "tool"]
    assert [e["state"] for e in steps] == ["started", "started", "finished", "finished"]
    assert steps[0]["detail"] == QUERY
    assert steps[0]["ref"] == steps[3]["ref"] != steps[2]["ref"] == steps[1]["ref"]
    assert steps[2]["queries"] == [QUERY]
    assert steps[3]["links"] == [{"title": "Publisher", "url": LINK}]


@pytest.mark.parametrize("mode", ["background", "draft", "disabled", "temporary", "auto"])
async def test_unavailable_outside_interactive_studio(mode, tmp_path, monkeypatch):
    owner = (
        None
        if mode == "temporary"
        else agent.Assistant(
            tmp_path, Store(tmp_path), "t", background=mode == "background", draft=mode == "draft"
        )
    )

    async def decision(*args, **kwargs):
        return "studio", 1

    monkeypatch.setattr(routing, "route", decision)
    calls = studio(monkeypatch, {"content": "Local"})
    events = [
        e
        async for e in models.stream(
            task=Task.CHAT,
            query=QUESTION,
            input="Input",
            model=Model(provider=Provider.AUTO, name="configured")
            if mode == "auto"
            else Model.studio(),
            web_search=mode != "disabled",
            tools=owner,
        )
    ]
    assert [event["text"] for event in events if event["type"] == "delta"] == ["Local"]
    assert all(t["name"] != "web_search" for t in calls[0].get("dynamicTools", []))
    assert templates.render("search/studio.md") not in calls[0].get("developerInstructions", "")


@pytest.mark.parametrize(
    "args",
    [
        None,
        {},
        {"query": None},
        {"query": QUERY, "context": "extra"},
        {"query": "Private note"},
        {"query": "Wheels editions"},
        {"query": "user@example.org"},
        {"query": "https://private.example.org/"},
        {"query": "Words 123 456 789"},
        {"query": "211 Fake Street"},
        {"query": "Words\nsecond line"},
        {"query": "Passcode 1234"},
        {"query": "Words " + "x" * 151},
    ],
)
async def test_rejected_queries_never_leave_studio_or_appear_in_activity(monkeypatch, args):
    calls = []
    monkeypatch.setattr(hosted, "stream", lambda *a, **kw: calls.append(a))
    lookup = public_search.Lookup(
        "configured", QUESTION + " Words 123 456 789 211 Fake Street Passcode 1234", [TOPIC]
    )
    steps = [step async for step in lookup.events(args, "t")]
    assert not calls
    assert "no evidence" in steps[-1]["content"]
    assert steps[0]["failed"] and "detail" not in steps[0]
    assert not steps[-1]["ok"]


def test_discovery_is_verified_and_scoped_to_attachment(tmp_path):
    owner = agent.Assistant(tmp_path, Store(tmp_path), "t")
    item = discovery()
    owner.attach_discovery(item | {"id": "wrong"})
    owner.attach_discovery(item | {"meta": item["meta"] | {"link": "http://local.invalid"}})
    owner.attach_discovery(item | {"meta": item["meta"] | {"topic": "Other subject"}})
    assert owner.public_topics == []
    assert public_search.public_query({"query": QUERY}, QUESTION, []) is None
    assert (
        public_search.public_query({"query": "museum hours"}, "When is the museum open?", [])
        == "museum hours"
    )


@pytest.mark.parametrize("mode", ["timeout", "missing_web", "uncited", "failure", "too_long"])
async def test_incomplete_lookup_is_visible_and_never_becomes_evidence(monkeypatch, mode):
    closed = []

    async def codex(*args, **kwargs):
        try:
            step = {"type": "tool", "label": "Web search", "ref": "op"}
            yield dict(step, state="started")
            if mode == "timeout":
                await asyncio.sleep(10)
            if mode == "failure":
                raise ValueError("Private diagnostic")
            if mode != "missing_web":
                yield dict(step, state="finished")
            yield {
                "type": "delta",
                "text": "x" * 6001
                if mode == "too_long"
                else "No link"
                if mode == "uncited"
                else PUBLIC,
            }
        finally:
            closed.append(True)

    monkeypatch.setattr(hosted, "stream", codex)
    monkeypatch.setattr(public_search, "TIMEOUT", 0.02)
    lookup = public_search.Lookup("configured", QUESTION, [TOPIC])
    events = [e async for e in lookup.events({"query": QUERY}, "t")]
    assert closed and events[-2]["failed"] and not events[-1]["ok"]
    assert "error" in json.loads(events[-1]["content"])
    assert "Private diagnostic" not in str(events)
    assert events[2]["state"] == "finished"


async def test_studio_blocks_search_after_two_attempts(tmp_path, monkeypatch):
    async def answer(*args, **kwargs):
        yield {"type": "tool", "label": "Web search", "state": "finished", "ref": "op"}
        yield {"type": "delta", "text": PUBLIC}

    monkeypatch.setattr(hosted, "stream", answer)
    owner = agent.Assistant(tmp_path, Store(tmp_path), "turn")
    owner.attach_discovery(discovery())
    calls = studio(
        monkeypatch, request(), request(TOPIC), request(TOPIC + " author"), {"content": "Done"}
    )
    events = [
        event
        async for event in models.stream(
            task=Task.CHAT,
            query=QUESTION,
            input=QUESTION,
            model=Model.studio(),
            web_search=True,
            tools=owner,
        )
    ]
    assert events[-1]["text"] == "Done"
    assert [call["success"] for call in calls[1:]] == [True, True, False]
    assert "limit reached" in calls[3]["contentItems"][0]["text"]


async def test_limits_and_cancellation(monkeypatch):
    calls = []
    closed = []

    async def codex(*args, **kwargs):
        calls.append(args)
        try:
            yield {"type": "tool", "state": "finished", "label": "Web search", "ref": "abc"}
            yield {"type": "delta", "text": PUBLIC}
        finally:
            closed.append(True)

    monkeypatch.setattr(hosted, "stream", codex)
    lookup = public_search.Lookup("configured", QUESTION, [TOPIC])
    for query, ok in [(QUERY, True), (QUERY.lower(), False), (TOPIC, False)]:
        steps = [e async for e in lookup.events({"query": query}, "ref")]
        assert steps[-1]["ok"] == ok
    assert len(calls) == 1
    abort = public_search.Lookup("configured", QUESTION, [TOPIC]).events({"query": QUERY}, "ref")
    await anext(abort)
    await anext(abort)
    await abort.aclose()
    assert closed == [True, True]


async def test_cancelling_studio_closes_nested_lookup(tmp_path, monkeypatch):
    opened = asyncio.Event()
    closed = asyncio.Event()

    async def delayed(*args, **kwargs):
        try:
            opened.set()
            await asyncio.Event().wait()
            yield {"type": "delta", "text": "Too late"}
        finally:
            closed.set()

    monkeypatch.setattr(hosted, "stream", delayed)
    actor = agent.Assistant(tmp_path, Store(tmp_path), "turn")
    actor.attach_discovery(discovery())
    studio(monkeypatch, request())

    async def run():
        async for _ in models.stream(
            task=Task.CHAT,
            query=QUESTION,
            input=QUESTION,
            model=Model.studio(),
            web_search=True,
            tools=actor,
        ):
            pass

    async with asyncio.timeout(2):
        job = asyncio.create_task(run())
        await opened.wait()
        job.cancel()
        with pytest.raises(asyncio.CancelledError):
            await job
        assert closed.is_set()
