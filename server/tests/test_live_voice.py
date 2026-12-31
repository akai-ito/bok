import json
from contextlib import asynccontextmanager
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from parallax import agent
from parallax.api import make_app
from parallax.database.settings import save as save_settings
from parallax.models import codex
from parallax.prompts import VOICE, render

OFFER = {"sdp": "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"}


@pytest.fixture
def voice(tmp_path, monkeypatch, request):
    interactive = getattr(request, "param", False)
    key = "x" * 44
    app = make_app(tmp_path, key)
    save_settings(tmp_path, {"complete": True, "chat_full": True})
    sent = []
    account = {"type": "chatgpt", "planType": "prolite"}

    @asynccontextmanager
    async def server(*, workspace=None):
        async def rpc(_, method, params):
            if method == "account/read":
                return {"account": account}
            assert method == "thread/start"
            actor = agent.Assistant(tmp_path, app.state.store, "trial")
            assert workspace == (actor.workspace if actor.full else None)
            assert params["sandbox"] == ("danger-full-access" if actor.full else "read-only")
            assert not params["config"]["features.apps"]
            assert params["config"]["features.shell_tool"] == actor.full
            assert params["config"]["mcp_servers"] == {}
            assert params["config"]["web_search"] == "live"
            assert params["ephemeral"] and params["baseInstructions"] == VOICE
            instructions = params["developerInstructions"]
            assert (VOICE + instructions).count(render("shared/requirements.md")) == 1
            expected = {tool["name"] for tool in actor.catalog()}
            if interactive:
                expected.update({"read_answer", "show_answer"})
            assert {t["name"] for t in params["dynamicTools"]} == expected
            assert ("show_answer" in instructions) == interactive
            return {"thread": {"id": "voice"}, "modelProvider": "openai", "model": params["model"]}

        async def send(event):
            sent.append(event)

        async def events():
            yield {"method": "thread/realtime/sdp", "params": {"sdp": "answer"}}
            yield {
                "method": "thread/realtime/transcript/delta",
                "params": {"role": "user", "delta": "How"},
            }
            yield {
                "method": "thread/realtime/transcript/done",
                "params": {"role": "user", "text": "How do I greet someone?"},
            }
            yield {
                "method": "item/completed",
                "params": {
                    "item": {
                        "id": "web",
                        "type": "webSearch",
                        "action": {"type": "search", "query": "French greetings"},
                    }
                },
            }
            yield {
                "method": "thread/realtime/transcript/done",
                "params": {"role": "assistant", "text": "Bonjour"},
            }
            yield {"method": "thread/realtime/error", "params": {"message": "private"}}

        yield ".", rpc, send, events

    monkeypatch.setattr(codex, "app_server", server)
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as client:
        yield client, account, sent, app.state.store


@pytest.mark.parametrize(
    "account", [None, {"type": "apiKey"}, {"type": "chatgpt", "planType": "free"}]
)
def test_requires_pro(voice, account):
    client, current, sent, _ = voice
    current.clear()
    current.update(account or {})
    response = client.post("/v1/voice/live", json=OFFER)
    assert response.json()["type"] == "error"
    assert not sent


def test_live_session(voice):
    client, _, sent, db = voice
    thread = str(uuid4())
    db.chats.begin("done", thread, "French lesson")
    db.chats.finish("done", "Ready", {})
    db.chats.begin("unfinished", thread, "Pending")
    response = client.post("/v1/voice/live", json={**OFFER, "thread": thread})
    answer, partial, question, activity, transcript, error = map(
        json.loads, response.text.splitlines()
    )
    assert answer == {"type": "answer", "sdp": "answer"}
    assert partial["text"] == "How"
    assert question["turn"]["question"] == "How do I greet someone?"
    assert activity["turn"]["result"]["tools"][0]["queries"] == ["French greetings"]
    assert transcript["turn"]["answer"] == "Bonjour"
    assert transcript["thread"] == thread
    assert transcript["turn"]["result"]["tools"][0]["label"] == "Web search"
    assert error["type"] == "error" and "private" not in response.text
    start, stop = sent
    assert start["params"]["transport"] == {"type": "webrtc", **OFFER}
    assert not start["params"]["includeStartupContext"]
    developer = start["params"]["initialItems"][0]
    assert developer["role"] == "developer"
    assert "French lesson" not in developer["text"]
    assert "show_answer" not in developer["text"]
    assert "Server shell access is on" in developer["text"]
    assert render("shared/requirements.md") in developer["text"]
    assert start["params"]["initialItems"][1:] == [
        {"role": "user", "text": "French lesson"},
        {"role": "assistant", "text": "Ready"},
    ]
    assert stop["method"] == "thread/realtime/stop"
    saved = client.get("/v1/threads/" + thread).json()
    assert len(saved) == 3
    latest = next(t for t in saved if t["id"] == transcript["turn"]["id"])
    assert latest["answer"] == "Bonjour"
    assert latest["result"] == transcript["turn"]["result"]


@pytest.mark.parametrize("voice", [True], indirect=True)
def test_live_interactive_tools_and_existing_view(voice):
    client, _, sent, db = voice
    thread = str(uuid4())
    view = {"id": str(uuid4()), "source": "private view source"}
    db.chats.begin("done", thread, "Show me a list")
    db.chats.finish("done", "Ready", {"canvas": view})
    client.post("/v1/voice/live", json={**OFFER, "thread": thread, "native_answers": True})
    instructions = sent[0]["params"]["initialItems"][0]["text"]
    assert "show_answer" in instructions and "read_answer" in instructions
    assert "already on screen" in instructions
    assert view["source"] not in instructions


def test_rejects_overrides(voice):
    client, _, sent, _ = voice
    assert client.post("/v1/voice/live", json={**OFFER, "config": {}}).status_code == 422
    assert (
        client.post("/v1/voice/live", json=OFFER, headers={"Authorization": ""}).status_code == 401
    )
    assert not sent


def test_background_access_does_not_grant_voice_shell(voice, tmp_path):
    client, _, sent, _ = voice
    save_settings(tmp_path, {"complete": True, "background_full": True})
    client.post("/v1/voice/live", json=OFFER)
    assert "shell access is off" in sent[0]["params"]["initialItems"][0]["text"]


def test_spoken_turns_and_interruption(voice):
    from parallax.live_voice import Transcript

    _, _, _, db = voice
    log = Transcript(db, None, "sample")
    assert not log.activity({"ref": "one", "state": "started", "label": "Search sources"})
    first = log.spoken("user", "Check my notebook")
    log.spoken("assistant", "I will check.")
    log.activity({"ref": "one", "state": "finished", "outcome": "1 match"})
    log.spoken("assistant", "Papillon.")
    second = log.spoken("user", "And now?")
    assert first["turn"]["id"] != second["turn"]["id"]
    a, b = db.chats.history(log.thread)
    assert a["answer"] == "I will check.\n\nPapillon."
    assert a["result"]["tools"][0]["state"] == "finished"
    assert b["result"]["status"] == "interrupted"
    assert b["result"]["tools"] == []


def test_hang_up_preserves_partial_reply_without_duplicating_final(voice):
    from parallax.live_voice import Transcript

    _, _, _, db = voice
    log = Transcript(db, None, "sample")
    log.spoken("user", "Practise French")
    log.partial = "Bon"
    log.spoken("assistant", "Bonjour")
    log.partial = "Ça va"
    log.interrupted()
    log.interrupted()
    (saved,) = db.chats.history(log.thread)
    assert saved["answer"] == "Bonjour\n\nÇa va"
    assert saved["result"]["status"] == "interrupted"
