import json
from uuid import uuid4

import httpx
from fastapi.testclient import TestClient

from parallax.api import make_app
from parallax.models import routing, studio
from parallax.models.codex import citations, public_event

key = "k" * 40


def test_studio_values():
    assert studio.studio_choice(
        {"thinking": {"values": [False, "off", "low", "high", "xhigh"], "default": "high"}}
    )["efforts"] == ["off", "low", "high", "xhigh"]
    assert (
        studio.studio_choice({"thinking": {"values": [False, True], "default": False}})["standard"]
        == "off"
    )
    assert not studio.studio_choice({})["efforts"]


def test_search_history_and_management(tmp_path, fake_model, onboarded):
    async def runner(*args, **kwargs):
        yield {"type": "title", "label": "Tea research"}
        yield public_event(
            "item/completed",
            {
                "item": {
                    "type": "webSearch",
                    "id": "a",
                    "action": {"type": "search", "queries": ["tea time", "tea time"]},
                    "results": [
                        {"title": "Tea", "url": "https://example.org", "content": "private"},
                        {"url": "file:///tmp/a"},
                        {"url": "https://user:password@example.org"},
                    ],
                }
            },
        )
        yield {"type": "delta", "text": "[Source](https://example.org/page)"}

    fake_model(runner)
    app = make_app(tmp_path, key)
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as c:
        t = str(uuid4())

        def send():
            return json.loads(
                c.post("/v1/chat", json={"thread": t, "question": "Tea?"}).text.splitlines()[-1]
            )

        done = send()
        assert done["tools"][0]["queries"] == ["tea time"]
        assert done["tools"][0]["links"] == [{"url": "https://example.org", "title": "Tea"}]
        assert done["citations"][0]["url"] == "https://example.org/page"
        path = "/v1/threads/" + t
        assert c.get(path).json()[0]["result"]["tools"] == done["tools"]
        assert c.get("/v1/threads").json()[0]["title"] == "Tea research"
        assert c.patch(path, json={"title": "   "}).status_code == 422
        assert c.patch(path, json={"title": "Break"}).is_success
        send()
        assert c.get("/v1/search?q=break").json()[0]["title"] == "Break"
        assert c.patch(path, json={"archived": True}).is_success
        assert not c.get("/v1/home").json()["recent"]
        assert not c.get("/v1/search?q=tea").json()
        assert c.get("/v1/threads?archived=true").json()[0]["id"] == t
        assert c.patch(path, json={"archived": False}).is_success
        assert c.get("/v1/home").json()["recent"][0]["id"] == t
        assert c.delete(path).is_success
        assert c.get(path).json() == []
        assert c.delete(path).status_code == 404


def test_photos_and_examples_arent_citations():
    text = (
        "![Lake](https://example.org/lake.jpg)\n"
        "[Credit](https://example.org/photo)\n"
        "See [Route](https://example.org/route) and [Map](https://example.org/route).\n"
        "\x60[Inline](https://example.org/inline)\x60\n"
        "~~~\n[Code](https://example.org/code)\n~~~\n"
    )
    assert citations(text) == [
        {"url": "https://example.org/photo", "title": "Credit"},
        {"url": "https://example.org/route", "title": "Route"},
    ]


def test_context_is_bounded_and_keeps_the_offer():
    turns = [{"question": "Old", "answer": "Forgotten"}] + [
        {
            "question": "A" * 500 + " end",
            "answer": "a" * 500 + "Want a chart?",
            "canvas": {"script": "Unneeded"},
            "sources": ["unrelated"],
        }
        for _ in range(3)
    ]
    recent = routing.recent_context(turns)
    assert len(recent) == 3
    assert all(len(t["user"]) <= 220 and t["user"].endswith(" end") for t in recent)
    assert all(
        len(t["assistant"]) <= 360 and t["assistant"].endswith("Want a chart?") for t in recent
    )
    assert "Unneeded" not in str(recent) and "unrelated" not in str(recent)


def test_studio_uses_lower_variation_only_for_structured_replies(monkeypatch):
    import asyncio
    from contextlib import asynccontextmanager

    sent = []

    class Response:
        def raise_for_status(self):
            pass

        async def aiter_lines(self):
            yield json.dumps(
                {
                    "message": {"content": "Answer"},
                    "done": True,
                    "prompt_eval_count": 1,
                    "eval_count": 1,
                }
            )

    @asynccontextmanager
    async def stream(self, method, url, json):
        sent.append(json)
        yield Response()

    async def run():
        for visual in (True, False):
            events = [event async for event in studio.stream("Prompt", structured=visual)]
            assert events[-1]["type"] == "usage"

    monkeypatch.setattr(studio, "STUDIO", "https://studio.example")
    monkeypatch.setattr(httpx.AsyncClient, "stream", stream)
    asyncio.run(run())
    assert sent[0]["options"] == {"temperature": 0.2}
    assert "options" not in sent[1]
