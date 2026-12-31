"""Only the owner-facing fields needed to explain work and reopen its sources."""

import json

import pytest
from fastapi.testclient import TestClient

from parallax import api, steps
from parallax.models import codex


def test_shell_details_and_exit_match_between_models():
    command = """rg -n -B 3 "river ferry" notes/"""
    detail = steps.activity("shell", {"command": command}, '{"exit":1,"output":"private data"}')
    assert detail == {
        "detail": "rg",
        "command": command,
        "outcome": "Exit 1",
        "failed": True,
    }
    item = {"type": "commandExecution", "command": command, "exitCode": 1, "id": "step"}
    event = codex.public_event("item/completed", {"item": item})
    assert all(event[key] == value for key, value in detail.items())


@pytest.mark.parametrize(
    "command",
    [
        "curl -u example:private https://example.org",
        "curl https://example:private@example.org/",
        "curl -H 'authorization: Bearer private' https://example.org",
        "curl https://example.org/?token=private",
        "export APP_SECRET='private value' && ./example",
        "python3 script.py --api-key private",
    ],
)
def test_hidden_arguments(command):
    detail = steps.activity("shell", {"command": command})
    assert "private" not in str(detail)
    assert "hidden" in detail["command"]


def test_search_and_open_use_the_same_small_previews():
    memory = {
        "id": "memory-example",
        "kind": "memory",
        "source": "Notebook",
        "date": "2026-01-03",
        "title": "Ferries",
        "body": "a" * 900,
        "revision": "internal",
    }
    message = {
        **memory,
        "id": "message-example",
        "kind": "message",
        "speaker": "Example",
        "source": "Telegram",
        "media": {"path": "internal"},
    }
    step = steps.activity(
        "search_sources", {"query": "ferry"}, json.dumps({"items": [memory, message]})
    )
    first, second = step["matches"]
    assert first["meta"] == {"linked": "example"}
    assert len(first["body"]) == 160
    assert second["meta"] == {"speaker": "Example", "outgoing": False}
    assert "internal" not in str(step)
    assert steps.activity("open_item", {"id": memory["id"]}, json.dumps(memory))["matches"] == [
        first
    ]
    assert "matches" not in steps.activity("open_item", {}, json.dumps(memory), False)


def test_activity_chat_result_points_to_exact_turn_only_while_visible(tmp_path):
    app = api.make_app(tmp_path, "k" * 40)
    db = app.state.store
    with TestClient(app, headers={"Authorization": "Bearer " + "k" * 40}) as client:
        db.chats.begin("first", "topic", "Ask about ferries")
        db.chats.finish("first", "Private answer", {"status": "complete"})
        db.chats.begin("second", "topic", "Ask about boats")
        result = client.get("/v1/records/chat-first").json()
        assert result["id"] == "topic"
        assert result["meta"]["match"] == "first"
        assert "Private answer" not in str(result)
        assert client.get("/v1/records/chat-second").status_code == 404
        db.chats.finish("second", "OK", {"status": "complete"})
        db.chats.edit("topic", archived=True)
        assert client.get("/v1/records/chat-first").status_code == 404
