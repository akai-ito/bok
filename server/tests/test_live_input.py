"""Drive the two authenticated HTTP paths against one offline, scripted Codex stream."""

import asyncio
import json
import threading
from contextlib import asynccontextmanager
from uuid import uuid4

import httpx
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from parallax import agent, live_voice
from parallax.api import make_app
from parallax.models import codex
from parallax.store import Store

TEXT = "/v1/voice/live/text"
LIVE = "/v1/voice/live"


class Wire:
    def __init__(self):
        self.offer = {"sdp": "v=0\r\n", "thread": str(uuid4()), "call": str(uuid4())}
        self.message = {k: self.offer[k] for k in ("thread", "call")}
        self.message.update(turn=str(uuid4()), text="Make it thirty.")
        self.inbox = asyncio.Queue()
        self.sent = asyncio.Queue()
        self.started = asyncio.Event()

    @asynccontextmanager
    async def server(self, **options):
        async def rpc(_, method, params):
            if method == "account/read":
                return {"account": {"type": "chatgpt", "planType": "pro"}}
            assert method == "thread/start"
            return {"thread": {"id": "live"}, "modelProvider": "openai", "model": params["model"]}

        async def events():
            yield {"method": "thread/realtime/sdp", "params": {"sdp": "answer"}}
            self.started.set()
            while True:
                yield await self.inbox.get()

        yield ".", rpc, self.sent.put, events

    def event(self, name, **params):
        self.inbox.put_nowait({"method": "thread/realtime/" + name, "params": params})

    def final(self, role, text):
        self.event("transcript/done", role=role, text=text)

    async def finish(self):
        self.event("closed")
        response = await self.stream
        assert response.status_code == 200
        return [json.loads(line) for line in response.text.splitlines()]

    def post(self):
        return asyncio.create_task(self.client.post(TEXT, json=self.message))


@pytest.fixture
async def wire(tmp_path, monkeypatch, onboarded):
    key = "x" * 44
    app = make_app(tmp_path, key)
    wire = Wire()
    monkeypatch.setattr(codex, "app_server", wire.server)
    wire.db = app.state.store
    async with httpx.AsyncClient(
        base_url="http://offline",
        transport=httpx.ASGITransport(app=app),
        headers={"Authorization": "Bearer " + key},
    ) as wire.client:
        wire.stream = asyncio.create_task(wire.client.post(LIVE, json=wire.offer))
        try:
            await asyncio.wait_for(wire.started.wait(), 3)
            assert (await wire.sent.get())["method"] == "thread/realtime/start"
            yield wire
        finally:
            wire.stream.cancel()
            await asyncio.gather(wire.stream, return_exceptions=True)


@pytest.mark.parametrize("echo", ["before", "after", "none"])
async def test_mixed_input_one_exchange_and_idempotent_retry(wire, echo):
    async with asyncio.timeout(5):
        wire.final("user", "Give me twenty minutes.")
        wire.event("transcript/delta", role="assistant", delta="Incomplete")
        message = wire.message
        post = wire.post()
        request = await wire.sent.get()
        assert request["method"] == "thread/realtime/appendText"
        assert request["params"] == {"threadId": "live", "role": "user", "text": message["text"]}
        assert not post.done()
        assert wire.db.chats.existing(message["turn"]) is None
        retry = wire.post()
        if echo == "before":
            wire.final("user", message["text"])
        wire.inbox.put_nowait({"id": request["id"], "result": {}})
        if echo == "after":
            wire.final("user", message["text"])
        for task in (post, retry, wire.post()):
            assert (await task).json() == {"turn": message["turn"]}
            assert wire.db.chats.existing(message["turn"])["question"] == message["text"]
        assert wire.sent.empty()
        conflict = await wire.client.post(TEXT, json=dict(message, text="New"))
        assert conflict.status_code == 409
        wire.event("transcript/delta", role="assistant", delta="All")
        wire.final("assistant", "All right.")
        wire.event("transcript/delta", role="user", delta="Make")
        wire.final("user", message["text"])
        events = await wire.finish()
        rows = wire.db.chats.history(message["thread"])
        assert [row["result"]["voiceInput"] for row in rows] == ["speech", "liveText", "speech"]
        assert rows[0]["answer"] == "Incomplete"
        assert rows[1]["answer"] == "All right."
        assert rows[1]["id"] == message["turn"]
        assert (
            next(part for part in events if part.get("text") == "All")["turnId"] == message["turn"]
        )
        assert [
            part["turn"]["id"]
            for part in events
            if part.get("role") == "user" and part["type"] == "exchange"
        ] == [row["id"] for row in rows]
        assert (await wire.post()).status_code == 409


async def test_reject_cross_thread_invalid_and_unacknowledged_text(wire):
    async with asyncio.timeout(5):
        c, m = wire.client, wire.message
        for change in ({"thread": str(uuid4())}, {"call": str(uuid4())}):
            assert (await c.post(TEXT, json=m | change)).status_code == 409
        for change in ({"role": "developer"}, {"text": "   "}, {"text": "x" * 12001}):
            assert (await c.post(TEXT, json=m | change)).status_code == 422
        assert (await c.post(TEXT, json=m, headers={"authorization": "wrong"})).status_code == 401
        assert (await c.post(LIVE, json=wire.offer)).status_code == 409
        assert (
            await c.post("/v1/chat", json={"thread": m["thread"], "question": "Double"})
        ).status_code == 409
        assert wire.sent.empty()
        first = wire.post()
        request = await wire.sent.get()
        wire.inbox.put_nowait({"id": request["id"], "error": {"message": "private reason"}})
        failed = await first
        assert failed.status_code == 502 and "private" not in failed.text
        second = wire.post()
        await wire.sent.get()
        await wire.finish()
        assert (await second).status_code == 502
        assert not wire.db.chats.history(m["thread"])
        wire.event("closed")
        again = await c.post(LIVE, json=wire.offer)
        assert again.status_code == 200


async def test_stream_cancel_releases_the_thread_and_does_not_commit_partial_speech(wire):
    async with asyncio.timeout(5):
        wire.final("user", "Keep the run.")
        wire.event("transcript/delta", role="user", delta="Maybe")
        while not wire.db.chats.history(wire.message["thread"]):
            await asyncio.sleep(0.005)
        wire.stream.cancel()
        await asyncio.gather(wire.stream, return_exceptions=True)
        assert (await wire.post()).status_code == 409
        wire.event("closed")
        assert (await wire.client.post(LIVE, json=wire.offer)).status_code == 200
        assert [
            event["text"] for event in live_voice.recent_items(wire.db, wire.message["thread"])
        ] == ["Keep the run."]


@pytest.mark.parametrize("disconnect_at", ["http.response.start", "http.response.body"])
async def test_disconnect_during_a_response_write_releases_the_call(
    tmp_path, monkeypatch, disconnect_at
):
    wire = Wire()
    monkeypatch.setattr(codex, "app_server", wire.server)
    app = FastAPI()
    active = set()
    live_voice.install(app, tmp_path, Store(tmp_path), active)
    live = next(route.endpoint for route in app.routes if route.path == LIVE)
    response = await live(live_voice.Offer(**wire.offer))

    async def send(message):
        if message["type"] == disconnect_at:
            raise asyncio.CancelledError

    # Keep the response alive so garbage collection cannot finish the call for us.
    with pytest.raises(asyncio.CancelledError):
        await response({"type": "http", "asgi": {"spec_version": "2.4"}}, None, send)
    assert not active
    if disconnect_at == "http.response.body":
        assert wire.sent.get_nowait()["method"] == "thread/realtime/start"
        assert wire.sent.get_nowait()["method"] == "thread/realtime/stop"


@pytest.mark.parametrize("hangup", [False, True])
async def test_late_tool_updates_only_the_original_turn(wire, monkeypatch, hangup):
    started = threading.Event()
    release = threading.Event()
    calls = []

    def blocked(self, name, args):
        calls.append(self.turn)
        started.set()
        assert release.wait(4)
        self.files.append({"id": "sample", "name": "day.txt"})
        return '{"title":"Ready"}', None, True

    monkeypatch.setattr(agent.Assistant, "call", blocked)
    thread = wire.message["thread"]
    async with asyncio.timeout(5):
        try:
            wire.final("user", "Look that up")
            wire.inbox.put_nowait(
                {
                    "id": "tool",
                    "method": "item/tool/call",
                    "params": {
                        "threadId": "live",
                        "callId": "lookup",
                        "tool": "open_item",
                        "arguments": {},
                    },
                }
            )
            assert await asyncio.to_thread(started.wait, 2)
            wire.final("user", "Wait a minute")
            while len(wire.db.chats.history(thread)) < 2:
                await asyncio.sleep(0.005)
            first, second = wire.db.chats.history(thread)
            assert first["result"]["tools"][0]["state"] == "started"
            if hangup:
                await wire.finish()
                assert "Check the source" in wire.db.chats.conversation_history(thread)[0]["answer"]
        finally:
            release.set()
        while wire.db.chats.history(thread)[0]["result"]["tools"][0]["state"] != "finished":
            await asyncio.sleep(0.005)
        assert calls == [first["id"]]
        a, b = wire.db.chats.history(thread)
        assert a["result"]["files"][0]["name"] == "day.txt"
        assert a["result"]["tools"][0]["outcome"] == "Ready"
        assert "Open item returned Ready" in wire.db.chats.conversation_history(thread)[0]["answer"]
        assert b == second and not b["result"]["tools"]
        if not hangup:
            assert (await wire.sent.get())["id"] == "tool"
            events = await wire.finish()
            assert events[-1]["turn"]["id"] == first["id"]
        else:
            assert (await wire.sent.get())["method"] == "thread/realtime/stop"
            assert wire.sent.empty()


def test_chat_and_call_retain_corrections_without_unfinished_answers(
    tmp_path, fake_model, onboarded
):
    db = Store(tmp_path)
    thread = str(uuid4())
    db.chats.begin("initial", thread, "Plan a run")
    db.chats.finish("initial", "Ready", {"steers": [{"text": "Outside please"}]})
    db.chats.begin("old", thread, "Actually, thirty")
    db.chats.finish("old", "Misleading", {"status": "interrupted", "tools": [], "model": "test"})
    db.chats.begin("cancelled", thread, "Discarded")
    db.chats.interrupt("cancelled")
    log = live_voice.Transcript(db, thread, "test")
    log.spoken("user", "Keep it easy.")
    log.partial = "Never trust this"
    log.interrupted()
    for index in range(7):
        db.chats.begin(str(index), thread, "Pending")
    assert [item["text"] for item in live_voice.recent_items(db, thread)] == [
        "Plan a run\nOutside please",
        "Ready",
        "Actually, thirty",
        "Keep it easy.",
    ]
    prompts = []

    async def runner(mode, question, prompt, **kw):
        prompts.append(json.loads(prompt))
        yield {"type": "delta", "text": "Okay"}

    key = "x" * 44
    fake_model(runner)
    with TestClient(make_app(tmp_path, key)) as client:
        response = client.post(
            "/v1/chat",
            headers={"Authorization": "Bearer " + key},
            json={"thread": thread, "question": "Continue in plain text"},
        )
        assert response.status_code == 200
    prior = prompts[0]["prior"]
    assert [q["question"] for q in prior] == ["Plan a run", "Actually, thirty", "Keep it easy."]
    assert [q["answer"] for q in prior] == ["Ready", "", ""]


@pytest.mark.parametrize("case", ["empty", "speech", "active", "started", "interrupted", "unknown"])
async def test_typed_handoff_only_for_confirmed_empty_transcript(wire, case):
    async with asyncio.timeout(5):
        post = wire.post()
        request = await wire.sent.get()
        wire.inbox.put_nowait({"id": request["id"], "result": {}})
        assert (await post).status_code == 200
        item = {
            "type": "handoff_request",
            "handoff_id": "delegation",
            "input_transcript": "",
            "active_transcript": [],
        }
        if case == "speech":
            item["input_transcript"] = "Make it thirty."
        elif case == "active":
            item["active_transcript"] = [{"role": "user", "text": "Make it thirty."}]
        elif case == "started":
            wire.inbox.put_nowait({"method": "turn/started", "params": {"threadId": "live"}})
        elif case == "interrupted":
            wire.event("transcript/delta", role="user", delta="Actually")
        elif case == "unknown":
            del item["active_transcript"]
        wire.event("itemAdded", item=item)
        wire.event("itemAdded", item=item)
        wire.event("itemAdded", item=dict(item, handoff_id="another"))
        await wire.finish()
        if case == "empty":
            task = wire.sent.get_nowait()
            assert task["method"] == "turn/start"
            assert task["params"]["threadId"] == "live"
            assert task["params"]["input"][0]["text"] == wire.message["text"]
        assert wire.sent.get_nowait()["method"] == "thread/realtime/stop"
        assert wire.sent.empty()
        assert len(wire.db.chats.history(wire.offer["thread"])) == 1
