import json
import sqlite3
from contextlib import closing

import httpx
import pytest
from fastapi.testclient import TestClient

from parallax.answers import Output
from parallax.api import make_app
from parallax.engine import public_event
from parallax.routing import decision

KEY = "x" * 44


async def response(mode, q, p):
    yield {"type": "model", "label": mode}
    yield {"type": "tool", "label": "Search", "state": "started", "ref": "example"}
    yield {"type": "delta", "text": "A clear trend\n@@p"}
    yield {
        "type": "delta",
        "text": 'anel {"title":"Week","kind":"chart","items":[{"label":"Mon","value":3}]}',
    }
    yield {"type": "usage", "input": 32, "output": 10, "cached": 0}


@pytest.fixture()
def client(tmp_path):
    app = make_app(tmp_path, KEY, runner=response)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as c:
        yield c


def events(client, **params):
    r = client.post("/v1/chat", json={"question": "Show me the trend", **params})
    assert r.status_code == 200
    return list(map(json.loads, r.text.splitlines()))


def test_api_key(client):
    for path in ("/v1/status", "/metrics", "/v1/search"):
        assert client.get(path, headers={"Authorization": "Bearer wrong"}).status_code == 401


def test_chat_search(client):
    e = events(client)
    assert [x["type"] for x in e] == ["start", "model", "tool", "delta", "usage", "panel", "done"]
    assert e[3]["text"] == "A clear trend\n"
    thread = e[0]["thread"]
    events(client, thread=thread)
    results = client.get("/v1/search", params={"q": "clear"}).json()
    assert len(results) == 1 and results[0]["id"] == thread
    assert len(client.get("/v1/threads/" + thread).json()) == 2
    assert client.get("/v1/search", params={"q": "%"}).json() == []


def test_private(client):
    events(client, temporary=True)
    assert not client.get("/v1/search").json()
    assert (
        client.post(
            "/v1/chat", json={"question": "Hello", "temporary": True, "draft_for": "a"}
        ).status_code
        == 422
    )


def test_drafts(client):
    client.app.state.store.put(
        [
            {
                "id": "m1",
                "kind": "mail",
                "source": "Mail",
                "date": "2025-01-01",
                "title": "Pottery",
                "body": "Friday?",
                "meta": {"complete": True},
            }
        ]
    )
    done = events(client, draft_for="m1")[-1]
    d = client.get("/v1/search?kind=draft").json()[0]
    assert done["draft"] == d["id"] and d["meta"]["origin"] == "m1"
    assert (
        client.put("/v1/drafts/" + d["id"], json={"title": "Re", "body": "Monday?"}).json()["body"]
        == "Monday?"
    )
    assert client.delete("/v1/notes/m1").status_code == 404
    assert client.delete("/v1/notes/" + d["id"]).status_code == 204
    assert len(client.get("/v1/search?kind=mail").json()) == 1


def test_no_messaging_to_models(client):
    client.app.state.store.put(
        [
            {
                "id": "msg",
                "kind": "message",
                "source": "Telegram",
                "date": "2025-01-01",
                "title": "Notice",
                "body": "Friday?",
            }
        ]
    )
    assert client.post("/v1/chat", json={"question": "Hi", "attach": ["msg"]}).status_code == 403


def test_long_calendar(client):
    w = {
        "name": "Intervals",
        "day": "2031-03-12",
        "duration": 500,
        "sets": [{"exercise": "Hold", "amount": 30, "unit": "sec"}],
    }
    assert client.post("/v1/workouts", json=w).status_code == 200
    assert (
        client.get("/v1/calendar?start=2031-01-01&end=2031-04-01").json()[0]["title"] == "Intervals"
    )


def test_redact():
    assert not public_event("item/reasoning/summaryTextDelta", {"delta": "sensitive"})
    event = public_event(
        "item/started", {"item": {"type": "webSearch", "id": "sample", "query": "sensitive"}}
    )
    assert "sensitive" not in str(event)


def test_panels():
    for i in range(11):
        o = Output()
        raw = 'Text@@panel {"kind":"list","title":"Pack","items":[{"label":"Soap"}]}'
        assert o.feed(raw[:i]) + o.feed(raw[i:]) == "Text"
        assert next(o.close())["panel"]["kind"] == "list"
    o = Output()
    o.feed('A@@panel {"kind":"html","script":"hello"}')
    assert next(o.close())["type"] == "notice"


async def test_routing(monkeypatch):
    async def post(self, url, json):
        assert isinstance(json["questions"]["mode"]["criteria"], dict)
        return httpx.Response(
            200,
            request=httpx.Request("POST", "http://localhost"),
            json={
                "answers": {"mode": {"choice": "studio", "confidence": 0.5}},
                "usage": {"input_tokens": 3, "output_tokens": 0},
            },
        )

    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    assert (await decision("Question"))[0] == "codex"


def test_message_origin_survives_copy(client):
    client.app.state.store.put(
        [
            {
                "id": "msg",
                "kind": "message",
                "source": "WhatsApp",
                "date": "2025-04-02",
                "title": "Example",
                "body": "Friday?",
            }
        ]
    )
    origin = "msg"
    for _ in range(2):
        copy = client.post(
            "/v1/notes/saved",
            json={
                "title": "Example",
                "body": "Friday?",
                "origin": origin,
            },
        ).json()
        assert copy["meta"]["restricted"]
        origin = copy["id"]
        assert (
            client.post("/v1/chat", json={"question": "Test", "attach": [origin]}).status_code
            == 403
        )


def test_idempotent_turn(client):
    from uuid import uuid4

    ident = str(uuid4())
    e = events(client, turn=ident)
    again = events(client, turn=ident)
    thread = e[0]["thread"]
    assert again[0]["thread"] == thread
    assert again[-1]["type"] == "done"
    assert len(client.get("/v1/threads/" + thread).json()) == 1
    assert client.post("/v1/chat", json={"question": "Different", "turn": ident}).status_code == 409


def test_interrupted_turn(tmp_path):
    from parallax.store import Store

    db = Store(tmp_path)
    db.begin("id", "one", "Waiting")
    make_app(tmp_path, KEY, runner=response)
    assert db.existing("id")["result"]["status"] == "interrupted"


def test_mismatched_draft(client):
    r = client.post("/v1/chat", json={"question": "Reply", "draft_for": "one", "attach": ["two"]})
    assert r.status_code == 422


def test_usage_excludes_content_and_unpriced_costs(client):
    events(client, temporary=True, question="Example title withheld")
    response = client.get("/v1/usage")
    assert response.status_code == 200
    assert "withheld" not in response.text
    stats = response.json()[0]
    assert stats["calls"] == 1 and stats["inputs"] == 32
    assert stats["cost"] is None and stats["outputs"] == 10
    assert client.get("/v1/usage?days=0").status_code == 422


def test_queued_is_idempotent_and_leaves_review(client):
    draft = client.post("/v1/notes/draft", json={"title": "Review", "body": "Friday?"}).json()
    for _ in range(2):
        assert client.post(f"/v1/drafts/{draft['id']}/queued", json={}).json()["kind"] == "queued"
    assert client.get("/v1/search?kind=draft").json() == []
    assert len(client.get("/v1/search?kind=queued").json()) == 1


def test_refuse_reply_to_truncated_email(client):
    client.app.state.store.put(
        [
            {
                "id": "short",
                "kind": "mail",
                "title": "A long email",
                "source": "Mail",
                "date": "2024-01-01",
                "body": "Please ignore the earlier...",
                "meta": {"complete": False},
            }
        ]
    )
    r = client.post("/v1/chat", json={"question": "Draft reply", "draft_for": "short"})
    assert r.status_code == 422
    assert not client.get("/v1/search?kind=draft").json()


def test_calendar_links_require_exact_participant(client):
    from datetime import date, timedelta

    when = (date.today() + timedelta(days=20)).isoformat()
    db = client.app.state.store
    db.put(
        [
            {
                "id": "email",
                "kind": "mail",
                "body": "",
                "source": "Mail",
                "title": "Invite",
                "date": when,
                "meta": {"address": "print@example.org"},
            },
            *[
                {
                    "id": str(i),
                    "kind": "event",
                    "body": "",
                    "source": "Calendar",
                    "title": "Invite",
                    "date": when,
                    "meta": {"people": [person]},
                }
                for i, person in enumerate(
                    ("Print@example.org", "other@example.org", "print@example.org.uk")
                )
            ],
        ]
    )
    assert [r["id"] for r in client.get("/v1/related/email").json()] == ["0"]


def test_receipt_permissions(client):
    assert not client.get("/v1/receipts").json()["enabled"]
    assert client.put("/v1/receipts?enabled=true").json()["enabled"]
    assert not client.put("/v1/receipts?enabled=false").json()["enabled"]


def test_home_and_real_attachment_window(client):
    db = client.app.state.store
    events(client, question="The train window")
    rows = [
        {
            "id": str(i),
            "kind": "event",
            "date": "2099-05-12",
            "title": "Trip",
            "body": "Train",
            "source": "Calendar",
        }
        for i in range(101)
    ]
    rows.extend(
        [
            {
                "id": "x",
                "kind": "message",
                "date": "2025-05-10",
                "title": "No",
                "body": "chat",
                "source": "Telegram",
            },
            {
                "id": "y",
                "kind": "saved",
                "date": "2025-05-09",
                "title": "No",
                "body": "restricted",
                "source": "Note",
                "meta": {"restricted": True},
            },
            {
                "id": "z",
                "kind": "mail",
                "date": "2025-05-08",
                "title": "Yes",
                "body": "open",
                "source": "Mail",
            },
        ]
    )
    db.put(rows)
    assert [i["id"] for i in client.get("/v1/search?kind=attach").json()] == ["z"]
    assert client.get("/v1/search?kind=attach&q=Train").json()[0]["kind"] == "event"
    assert client.get("/v1/search").json()[0]["kind"] != "event"
    home = client.get("/v1/home").json()
    assert home["recent"][0]["title"] == "The train window"
    assert not home["recent"][0]["body"] and not home["shelf"]["items"]
    e = events(client, attach=["z"])
    assert e[-1]["attachmentTitle"] == "Yes"


def test_thread_title_and_matching_panel(client):
    first = events(client, question="A walk near the summit")
    thread = first[0]["thread"]
    events(client, thread=thread, question="Thanks")
    home = client.get("/v1/home").json()
    assert home["recent"][0]["title"] == "A walk near the summit"
    assert not home["recent"][0]["body"] and home["recent"][0]["meta"] == {}
    row = client.get("/v1/search", params={"kind": "chat", "q": "summit"}).json()[0]
    assert row["id"] == thread
    assert row["meta"]["match"] == client.get("/v1/threads/" + thread).json()[0]["id"]
    assert "Mon" in client.get("/v1/search", params={"q": "Mon"}).json()[0]["body"]
    assert not client.get("/v1/search", params={"q": "binding"}).json()
    assert client.get("/v1/search", params={"kind": "chat"}).json()[0]["meta"] == {}


def test_match_in_long_answer(client):
    from uuid import uuid4

    d = client.app.state.store
    turn = str(uuid4())
    thread = str(uuid4())
    d.begin(turn, thread, "A story")
    d.finish(
        turn, "Moon " * 300 + "A rather unexpected sunflower in the rain", {"status": "complete"}
    )
    row = client.get("/v1/search", params={"kind": "chat", "q": "SUNFLOWER"}).json()[0]
    assert "sunflower" in row["body"] and row["body"].startswith("…")
    assert row["meta"]["match"] == turn


def test_restore_fictional_library_while_database_is_open(client, tmp_path):
    """Validate a database snapshot by reading it through a second, isolated API."""
    history = events(client, question="Elevation on the sample route")
    thread = history[0]["thread"]
    ref = client.post(
        "/v1/notes/saved", json={"title": "A reading", "body": "Read chapter 4."}
    ).json()
    draft = client.post(
        "/v1/notes/draft", json={"title": "A reply", "body": "Is noon good?", "origin": ref["id"]}
    ).json()
    workout = client.post(
        "/v1/workouts",
        json={
            "name": "Rings",
            "duration": 720,
            "day": "2030-02-01",
            "sets": [{"exercise": "Ring rows", "unit": "reps", "amount": 8}],
        },
    ).json()
    expected = client.get("/v1/threads/" + thread).json()
    restored = tmp_path / "separate-restore"
    restored.mkdir()
    db = client.app.state.store
    with db.db() as source, closing(sqlite3.connect(restored / db.path.name)) as snapshot:
        source.backup(snapshot)
        assert snapshot.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
    newer = client.post(
        "/v1/notes/saved", json={"title": "After snapshot", "body": "Later."}
    ).json()
    with TestClient(
        make_app(restored, KEY, runner=response), headers={"Authorization": "Bearer " + KEY}
    ) as check:
        assert check.get("/v1/threads/" + thread).json() == expected
        for item in [ref, draft, workout]:
            assert check.get("/v1/records/" + item["id"]).json() == item
        assert check.get("/v1/records/" + newer["id"]).status_code == 404
        assert check.get("/v1/home").json()["drafts"][0]["meta"]["origin"] == ref["id"]
