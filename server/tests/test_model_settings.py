"""Use the real task settings and HTTP boundary with synthetic provider catalogues."""

import json
from unittest.mock import AsyncMock

import pytest
from fastapi.testclient import TestClient

from parallax import api, chat
from parallax.database import settings
from parallax.models import Task, preferences, routing, studio

KEY = "x" * 40


@pytest.fixture
def client(onboarded, monkeypatch):
    monkeypatch.setattr(routing, "DEFAULT_MODEL", "default")
    choices = [
        {"id": "default", "name": "Default", "standard": "medium", "efforts": ["medium", "high"]},
        {"id": "fast", "name": "Fast", "standard": "low", "efforts": ["low"]},
    ]
    monkeypatch.setattr(api, "available_models", AsyncMock(return_value=choices))
    monkeypatch.setattr(studio, "studio_model", AsyncMock(return_value={"efforts": ["on", "off"]}))
    monkeypatch.setattr(chat, "name_chat", AsyncMock())
    with TestClient(api.make_app(onboarded, KEY), headers={"Authorization": "Bearer " + KEY}) as c:
        yield c


def task(response, name):
    assert response.is_success, response.text
    return next(row for row in response.json()["tasks"] if row["task"] == name)


def test_complete_catalogue_and_sparse_resets(client):
    first = client.get("/v1/models")
    assert first.json()["codex_default"] == "default"
    assert {row["task"] for row in first.json()["tasks"]} == set(Task)
    assert all(
        row["overrides"] == {} and row["defaults"] == row["effective"]
        for row in first.json()["tasks"]
    )
    assert task(first, "discovery_selection")["providers"] == ["studio"]
    assert task(first, "routing")["fields"] == ["timeout_seconds"]
    assert task(first, "message_learning")["effective"]["provider"] == "studio"
    path = "/v1/models/daily_quote"
    patch = {"model": "fast", "reasoning": "low", "timeout_seconds": 40, "max_attempts": 3}
    changed = task(client.put(path, json=patch), "daily_quote")
    assert changed["overrides"] == patch
    updated = task(client.put(path, json={"model": None}), "daily_quote")
    assert updated["overrides"] == {"timeout_seconds": 40, "max_attempts": 3}
    assert updated["effective"]["model"] == "default"
    assert task(client.delete(path), "daily_quote") == task(first, "daily_quote")
    assert not preferences.saved(client.app.state.store)


def test_provider_change_inherits_only_supported_fields(client):
    path = "/v1/models/message_review"
    hosted = task(
        client.put(path, json={"provider": "codex", "model": "fast", "reasoning": "low"}),
        "message_review",
    )
    assert hosted["defaults"]["provider"] == "studio"
    assert hosted["defaults"]["model"] == "default"
    assert hosted["effective"]["model"] == "fast"
    assert hosted["effective"]["web_search"]
    local = task(client.put(path, json={"provider": None}), "message_review")
    assert not local["overrides"]
    assert local["effective"]["model"] == studio.LOCAL
    assert not local["effective"]["web_search"]
    assert "web_search" not in local["fields"]


@pytest.mark.parametrize(
    "name,patch",
    [
        ("chat", {"shell": True}),
        ("chat", {"max_attempts": 2}),
        ("chat", {"timeout_seconds": True}),
        ("chat", {"reasoning": "invalid"}),
        ("daily_quote", {"max_attempts": 4}),
        ("mail_review", {"max_attempts": 2}),
        ("message_review", {"reasoning": "high"}),
        ("discovery_selection", {"provider": "codex"}),
        ("discovery", {"web_search": False}),
        ("interactive_answer", {"shell": True}),
        ("live_voice", {"provider": "studio"}),
        ("editorial", {"model": "fast"}),
    ],
)
def test_unsupported_choice_never_saved(client, name, patch):
    assert client.put("/v1/models/" + name, json=patch).status_code == 422
    assert not preferences.saved(client.app.state.store)


def test_turn_uses_settings_and_access_is_a_hard_limit(client, fake_model):
    received = []

    async def run(provider, query, data, **options):
        received.append((provider, json.loads(data), options))
        yield {"type": "delta", "text": "Ready"}

    def ask(**choices):
        response = client.post("/v1/chat", json={"question": "Hello", **choices})
        assert response.is_success, response.text
        return received[-1]

    fake_model(run)
    names = {"preferred_name": "Reader {{ source }}", "assistant_name": "Guide"}
    assert client.put("/v1/setup", json={**names, "chat_full": True}).is_success
    path = "/v1/models/chat"
    patch = {"provider": "studio", "reasoning": "off", "web_search": False, "shell": True}
    assert client.put(path, json=patch).is_success
    provider, data, options = ask()
    assert provider == "studio" and options["effort"] == "off"
    assert options["assistant"].full and not options["search"]
    assert names.items() <= data.items() and names["preferred_name"] not in options["instructions"]
    provider, data, options = ask(mode="codex", model="fast", temporary=True)
    assert provider == "codex" and options["model"] == "fast" and options["effort"] is None
    assert not options["search"] and "assistant" not in options
    assert not names.keys() & data.keys()
    assert client.put("/v1/setup", json={"chat_full": False}).is_success
    state = task(client.put(path, json={"timeout_seconds": 45}), "chat")
    assert state["sources"]["shell"] == "Access disabled" and not state["effective"]["shell"]
    assert not ask()[2]["assistant"].full
    assert preferences.saved(client.app.state.store)["chat"].provider == "studio"


def test_owner_updates_keep_activation_times_separate(client):
    db = client.app.state.store
    assert client.put("/v1/receipts?enabled=true").is_success
    with db.db() as conn:
        before = settings.receipt_since(conn)
        assert before is not None
        conn.execute("BEGIN IMMEDIATE")
        assert settings.load(db.path.parent).setup.complete
    assert client.put(
        "/v1/setup", json={"preferred_name": "  Reader  ", "history": "90"}
    ).is_success
    state = settings.load(db.path.parent)
    assert state.personal.preferred_name == "Reader" and state.learning.history == "90"
    assert state.automation.receipts_since == before
    assert "receipts_since" not in state.snapshot()
    assert client.put("/v1/setup", json={"receipts_since": None}).status_code == 422
