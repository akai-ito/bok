import asyncio
import json
from contextlib import asynccontextmanager
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from parallax import api
from parallax.models import studio
from parallax.steering import Inactive, Steering


async def test_codex_confirmation_is_bound_to_turn_and_followup():
    requests, events = [], []
    channel = Steering(events.append)

    async def send(request):
        requests.append(request)

    channel.start((send, "thread", "running"))
    item = {"id": str(uuid4()), "text": "Prefer the later option."}

    async def submit(turn):
        task = asyncio.create_task(channel.send(item))
        await asyncio.sleep(0)
        req = requests[-1]
        assert req["method"] == "turn/steer"
        assert req["params"]["expectedTurnId"] == "running"
        assert req["params"]["clientUserMessageId"] == item["id"]
        assert channel.receive({"id": req["id"], "result": {"turnId": turn}})
        await task

    with pytest.raises(Inactive):
        await submit("other")
    assert not channel.items
    await submit("running")
    await channel.send(item)
    with pytest.raises(Inactive):
        await channel.send(item | {"text": "changed"})
    assert len(requests) == 2
    assert events == [{"type": "steerable"}, {"type": "steer", "steers": [item]}]
    pending = asyncio.create_task(channel.send(item | {"id": str(uuid4())}))
    await asyncio.sleep(0)
    channel.close()
    with pytest.raises(Inactive):
        await pending


async def test_studio_inserts_after_tool_and_drops_unexecuted_calls(monkeypatch):
    channel = Steering(lambda event: None)
    item = {"id": str(uuid4()), "text": "Stop looking and summarise."}
    calls = []

    class Actor:
        def instructions(self):
            return ""

        def catalog(self, studio):
            return []

        def call(self, name, args):
            calls.append(name)
            return "useful result", None, True

    class Response:
        def raise_for_status(self):
            pass

        async def aiter_lines(self):
            message = (
                {"content": "Summary"}
                if calls
                else {
                    "tool_calls": [
                        {"function": {"name": name, "arguments": {}}}
                        for name in ("open_item", "other")
                    ]
                }
            )
            yield json.dumps(
                {"message": message, "done": True, "prompt_eval_count": 1, "eval_count": 1}
            )

    @asynccontextmanager
    async def stream(self, method, url, json):
        if calls:
            history = json["messages"]
            assert len(history[-3]["tool_calls"]) == 1
            assert history[-2]["content"] == "useful result"
            assert history[-1] == {"role": "user", "content": item["text"]}
        yield Response()

    monkeypatch.setattr(studio, "STUDIO", "https://studio.example")
    monkeypatch.setattr(httpx.AsyncClient, "stream", stream)
    events = []
    async for event in studio.stream("Read", assistant=Actor(), steering=channel):
        if event.get("state") == "finished":
            await channel.send(item)
        events.append(event)
    assert calls == ["open_item"] and events[-1]["text"] == "Summary"
    assert not channel.active and not channel.changed


def test_revision_replaces_answer_and_keeps_activity_and_history(tmp_path, fake_model, onboarded):
    item = {"id": str(uuid4()), "text": "A revision"}
    turn = str(uuid4())

    async def runner(*args, steering, **kwargs):
        steering.start()
        yield {"type": "tool", "state": "finished", "label": "Notebook", "ref": "one"}
        yield {"type": "delta", "text": "Old fragment"}
        await steering.send(item)
        yield {"type": "revision"}
        yield {"type": "delta", "text": "Revised answer."}

    fake_model(runner)
    app = api.make_app(tmp_path, "x" * 40)
    with TestClient(app, headers={"Authorization": "Bearer " + "x" * 40}) as c:
        events = [
            json.loads(line)
            for line in c.post(
                "/v1/chat", json={"question": "Original", "turn": turn}
            ).text.splitlines()
        ]
        assert events[-1]["type"] == "done"
        thread = events[0]["thread"]
        (single,) = c.get("/v1/threads/" + thread).json()
        assert single["answer"] == "Revised answer."
        assert single["result"]["tools"][0]["ref"] == "one"
        assert single["result"]["steers"] == [item]
        url = "/v1/turns/" + turn + "/steer"
        assert c.post(url, json=item).json() == {"steers": [item]}
        assert c.post(url, json=item | {"id": str(uuid4())}).status_code == 409
