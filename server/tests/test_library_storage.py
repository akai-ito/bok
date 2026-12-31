"""Relationships are live while the source exists. Explicit saves survive deletion."""

from datetime import date
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from parallax import api, discoveries, discovery_context
from parallax.database import quotes, settings


@pytest.fixture
def client(tmp_path):
    settings.save(tmp_path, {"complete": True})
    token = "a" * 40
    with TestClient(
        api.make_app(tmp_path, token), headers={"Authorization": "Bearer " + token}
    ) as c:
        yield c


def test_save_and_delete_thread_atomically(client):
    db = client.app.state.store
    thread = str(uuid4())
    db.chats.begin("first", thread, "What is a fold?")
    db.chats.finish("first", "A fold reduces a list.", {"status": "complete"})
    db.chats.begin("second", thread, "Another question")
    db.chats.finish("second", "An unrelated answer.", {"status": "complete"})
    request = {"turn_id": "first"}
    entry = client.post("/v1/notes/saved", json=request).json()
    assert client.post("/v1/notes/saved", json=request).json() == entry
    assert entry["body"] == "A fold reduces a list."
    with db.db() as conn:
        assert tuple(conn.execute("SELECT turn_id,snapshot FROM saved_items").fetchone()) == (
            "first",
            None,
        )
        conn.execute("INSERT INTO tool_runs(turn, entry) VALUES('first','{}')")
    assert client.delete(f"/v1/threads/{thread}").json() == {"ok": True}
    assert db.chats.existing("first") is None and db.chats.existing("second") is None
    preserved = db.get(entry["id"])
    assert preserved["body"] == entry["body"] and preserved["title"] == entry["title"]
    assert "origin" not in preserved["meta"]
    assert db.search("unrelated", "", 20, 0) == []
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM tool_runs").fetchone()
        assert conn.execute("SELECT snapshot FROM saved_items WHERE turn_id IS NULL").fetchone()[0]
        assert not conn.execute("PRAGMA foreign_key_check").fetchall()
    assert client.delete("/v1/notes/" + entry["id"]).status_code == 204
    assert db.get(entry["id"]) is None


def test_saves_validate_one_complete_target(client):
    db = client.app.state.store
    db.chats.begin("pending", "thread", "Loading")
    for data, status in [
        ({"turn_id": "pending"}, 404),
        ({"quote_id": "missing"}, 404),
        ({"quote_id": "missing", "turn_id": "pending"}, 422),
        ({"turn_id": "missing", "body": "fake", "title": "Bok"}, 422),
        ({}, 422),
    ]:
        assert client.post("/v1/notes/saved", json=data).status_code == status
    assert db.search("", "saved", 10, 0) == []


def test_same_day_replacements_keep_saved_quote_outside_prompt_window(client):
    db = client.app.state.store

    def selection(i):
        return quotes.DailyQuote(
            day=date(2031, 3, 15),
            text=f"Page {i}.",
            author="Example",
            source="A book",
            reason="Sample",
        )

    first = selection(1)
    quotes.add(db, first)
    saved = client.post("/v1/notes/saved", json={"quote_id": first.id}).json()
    for i in range(2, 36):
        quotes.add(db, selection(i))
    history = quotes.recent(db, limit=30)
    assert len(history) == 30 and history[0].text == "Page 35."
    assert len(quotes.recent(db, limit=100)) == 35
    assert db.get(saved["id"])["body"].startswith("“Page 1.”")
    assert client.post("/v1/notes/saved", json={"quote_id": first.id}).json() == saved
    assert len(db.search("", "saved", 3, 0)) == 1


def test_multiple_origins_and_live_bookmark_are_stored_once(client):
    db = client.app.state.store
    discovery = {
        "id": "sample",
        "kind": "discovery",
        "title": "A festival",
        "date": "2030-01-01",
        "source": "Sample",
        "body": "A programme",
        "meta": {
            "state": "new",
            "category": "festival",
            "link": "https://example.org",
            "discovery": {"origins": ["first", "second", "first"], "images": []},
        },
    }
    db.put([discovery])
    assert discoveries.respond(db, "sample", "saved")
    assert discoveries.respond(db, "sample", "read")
    assert discoveries.respond(db, "sample", "love")
    discovery_context.attach(
        db, "sample", ["third"], None, update={"date": "2030-02-01", "body": "Another screening"}
    )
    [saved] = db.search("", "saved", 5, 0)
    assert saved["meta"]["loved"] and saved["meta"]["reading"] == "unread"
    assert saved["meta"]["discovery"]["origins"] == ["first", "second", "third"]
    assert len(db.search("festival", "", 10, 0)) == 1
    with db.db() as conn:
        assert tuple(conn.execute("SELECT discovery_id,snapshot FROM saved_items").fetchone()) == (
            "sample",
            None,
        )
        assert tuple(
            conn.execute("""SELECT json_type(content,'$.discovery.origins'),json_type(content,'$.loved'),
                   json_type(content,'$.state') FROM discoveries""").fetchone()
        ) == (None, None, None)
    assert db.delete(saved["id"]) and db.get("sample")["meta"]["state"] == "new"
