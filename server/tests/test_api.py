import json
import sqlite3
from contextlib import closing

import httpx
import pytest
from fastapi.testclient import TestClient

from parallax.api import make_app
from parallax.models import metrics, routing, studio
from parallax.models.codex import public_event
from parallax.prompts import ASSISTANT

KEY = "x" * 44


async def response(mode, query, data, **options):
    yield {"type": "model", "label": mode}
    if not options.get("search"):
        assert json.loads(data)["request"] == query
        assert "requested draft reply" not in query
        assert "Draft a reply" in options["instructions"]
        assert "Never send or save" in options["instructions"]
        assert "bok-update" not in options["instructions"]
        assert "write_page" not in options["instructions"]
        yield {"type": "delta", "text": "Friday works."}
        return
    yield {"type": "tool", "label": "Search", "state": "started", "ref": "example"}
    yield {"type": "delta", "text": "A clear trend\n```bo"}
    yield {
        "type": "delta",
        "text": 'k\nfunction Answer(){return <Col><Title>Week</Title><BarChart label="Sales" labels={["Mon"]} values={[3]}/></Col>}\n```',
    }
    yield {"type": "usage", "input": 32, "output": 10, "cached": 0}


@pytest.fixture()
def before_setup(tmp_path, fake_model):
    fake_model(response)
    app = make_app(tmp_path, KEY)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as c:
        yield c


@pytest.fixture
def client(before_setup, onboarded):
    return before_setup


def events(client, **params):
    r = client.post(
        "/v1/chat", json={"question": "Show me the trend", "native_answers": True, **params}
    )
    assert r.status_code == 200
    return list(map(json.loads, r.text.splitlines()))


def test_api_key(client):
    for path in ("/v1/status", "/metrics", "/v1/search"):
        assert client.get(path, headers={"Authorization": "Bearer wrong"}).status_code == 401


def test_chat_search(client):
    e = events(client)
    assert [x["type"] for x in e] == ["start", "model", "tool", "delta", "canvas", "done"]
    assert e[3]["text"].strip() == "A clear trend"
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


def test_workout_retry_respects_saved_session_and_other_records(client):
    from uuid import uuid4

    path = "/v1/workouts"
    body = {
        "id": str(uuid4()),
        "day": "2031-04-02",
        "name": "Circuit",
        "duration": 200,
        "sets": [{"exercise": "Dip", "amount": 4, "unit": "reps"}],
    }
    assert client.post(path, json={**body, "sets": []}).status_code == 422
    first = client.post(path, json=body)
    assert first.status_code == 200
    assert client.post(path, json=body).json() == first.json()
    assert client.post(path, json={**body, "duration": 300}).status_code == 409
    assert client.get("/v1/search?kind=workout").json() == [first.json()]
    draft = client.post("/v1/notes/draft", json={"title": "Review", "body": "Friday?"}).json()
    assert client.post(path, json={**body, "id": draft["id"]}).status_code == 409
    assert client.get("/v1/records/" + draft["id"]).json() == draft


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
    assert client.app.state.store.get("m1")["body"] == "Friday?"


def test_no_messaging_to_models(before_setup):
    before_setup.app.state.store.put(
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
    db = before_setup.app.state.store
    assert db.restricted(db.get("msg"))
    assert (
        before_setup.post("/v1/chat", json={"question": "Hi", "attach": ["msg"]}).status_code == 409
    )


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


def test_completed_drawing_survives_replay(client):
    from uuid import uuid4

    turn = str(uuid4())
    sent = events(client, turn=turn)
    replay = events(client, turn=turn)
    view = sent[-1]["canvas"]
    assert view["complete"] and view["id"] == turn
    assert next(e["canvas"] for e in replay if e["type"] == "canvas") == view
    assert replay[-1]["canvas"] == view
    assert all("function Answer" not in event.get("text", "") for event in replay)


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
    monkeypatch.setattr(studio, "STUDIO", "https://studio.example")
    assert (await routing.route("Question", []))[0] == "codex"


def test_message_origin_survives_copy(before_setup):
    before_setup.app.state.store.put(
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
        copy = before_setup.post(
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
            before_setup.post("/v1/chat", json={"question": "Test", "attach": [origin]}).status_code
            == 409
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
    db.chats.begin("id", "one", "Waiting")
    make_app(tmp_path, KEY)
    assert db.chats.existing("id")["result"]["status"] == "interrupted"


def test_mismatched_draft(client):
    r = client.post("/v1/chat", json={"question": "Reply", "draft_for": "one", "attach": ["two"]})
    assert r.status_code == 422


def test_model_usage_only_reaches_metrics(client):
    reply = events(client, question="Example title withheld")
    assert client.get("/v1/usage").status_code == 404
    assert "usage" not in str(reply)
    thread = reply[0]["thread"]
    assert "usage" not in client.get(f"/v1/threads/{thread}").json()[0]["result"]
    assert "usage" not in client.app.state.store.chats.history(thread)[0]["result"]
    with client.app.state.store.db() as db:
        assert not db.execute(
            "SELECT 1 FROM sqlite_schema WHERE name IN ('usage','response_times')"
        ).fetchone()
    body = client.get("/metrics").text
    assert "withheld" not in body
    assert "bok_model_tokens_total{" in body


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


def test_calendar_links_require_exact_participant(before_setup):
    from datetime import date, timedelta

    when = (date.today() + timedelta(days=20)).isoformat()
    db = before_setup.app.state.store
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
    assert [r["id"] for r in before_setup.get("/v1/related/email").json()] == ["0"]


def test_receipt_permissions(client):
    assert not client.get("/v1/receipts").json()["enabled"]
    assert client.put("/v1/receipts?enabled=true").json()["enabled"]
    assert not client.put("/v1/receipts?enabled=false").json()["enabled"]


def test_home_and_real_attachment_window(before_setup):
    db = before_setup.app.state.store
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
    assert [i["id"] for i in before_setup.get("/v1/search?kind=attach").json()] == ["z"]
    assert before_setup.get("/v1/search?kind=attach&q=Train").json()[0]["kind"] == "event"
    assert before_setup.get("/v1/search").json()[0]["kind"] != "event"
    assert before_setup.post("/v1/setup/finish", json={}).json()["complete"]
    events(before_setup, question="The train window")
    home = before_setup.get("/v1/home").json()
    assert home["recent"][0]["title"] == "Week"
    assert not home["recent"][0]["body"] and not home["shelf"]["items"]
    e = events(before_setup, attach=["z"])
    assert e[-1]["attachmentTitle"] == "Yes"


def test_thread_title_and_matching_drawing(client):
    first = events(client, question="A walk near the summit")
    thread = first[0]["thread"]
    events(client, thread=thread, question="Thanks")
    home = client.get("/v1/home").json()
    assert home["recent"][0]["title"] == "Week"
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
    d.chats.begin(turn, thread, "A story")
    d.chats.finish(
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
    with TestClient(make_app(restored, KEY), headers={"Authorization": "Bearer " + KEY}) as check:
        assert check.get("/v1/threads/" + thread).json() == expected
        for item in [ref, draft, workout]:
            assert check.get("/v1/records/" + item["id"]).json() == item
        assert check.get("/v1/records/" + newer["id"]).status_code == 404
        assert check.get("/v1/home").json()["drafts"][0]["meta"]["origin"] == ref["id"]


@pytest.mark.parametrize(
    "payload",
    [
        "BLOCKED\nWhich date should I confirm? Nothing was saved.",
        "Context\n```bok\nfunction Answer(){}\n```",
        "```jsx\nfunction Answer(){}\n```",
    ],
)
def test_invalid_draft_stops_before_save(tmp_path, payload, fake_model, onboarded):
    async def runner(mode, query, prompt, **options):
        yield {"type": "delta", "text": payload}

    fake_model(runner)
    app = make_app(tmp_path, KEY)
    db = app.state.store
    db.put(
        [
            {
                "id": "source",
                "kind": "mail",
                "title": "Example",
                "source": "Mail",
                "body": "Hello",
                "meta": {"complete": True},
                "date": "2030-01-01",
            }
        ]
    )
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as client:
        result = events(client, draft_for="source")
        assert result[-1]["type"] == "error"
        assert db.chats.existing(result[0]["turn"])["result"]["status"] == "interrupted"
        assert not db.search("", "draft", 10, 0)


def test_first_output_counts_canvas_and_uses_auto_provider(tmp_path, fake_model, onboarded):
    async def runner(mode, query, prompt, **options):
        yield {
            "type": "tool",
            "label": "Local route",
            "ref": "route",
            "state": "finished",
            "engine": "studio",
        }
        yield {"type": "model", "label": "local-example"}
        yield {
            "type": "delta",
            "text": "```bok\nfunction Answer(){return <Col><Text>Umbrella</Text></Col>}\n```",
        }

    fake_model(runner)
    app = make_app(tmp_path, KEY)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as client:
        assert events(client, mode="auto")[-1]["type"] == "done"
        assert any(
            s.name == "bok_model_first_token_seconds_count"
            and s.labels["provider"] == "studio"
            and s.value >= 1
            for metric in metrics.registry.collect()
            for s in metric.samples
        )


def test_model_defaults_and_one_off_override(tmp_path, monkeypatch, fake_model, onboarded):
    from parallax import api

    monkeypatch.setattr(routing, "DEFAULT_MODEL", "gpt-6.1-terra")

    async def catalogue():
        return [
            {"id": m, "name": m, "efforts": ["low", "high"], "standard": "low"}
            for m in ("gpt-6.1-terra", "example")
        ]

    monkeypatch.setattr(api, "available_models", catalogue)
    sent = []

    async def runner(mode, query, prompt, **options):
        sent.append(options)
        yield {"type": "delta", "text": "Done."}

    fake_model(runner)
    app = make_app(tmp_path, KEY)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as client:

        def task(response, name):
            return next(row for row in response.json()["tasks"] if row["task"] == name)

        assert task(client.get("/v1/models"), "chat")["effective"]["model"] == "gpt-6.1-terra"
        assert client.put("/v1/models/draft", json={"model": "no-such-model"}).status_code == 422
        assert client.put("/v1/models/other", json={"model": "example"}).status_code == 404
        changed = task(client.put("/v1/models/draft", json={"model": "example"}), "draft")
        assert changed["overrides"] == {"model": "example"}
        app.state.store.put(
            [
                {
                    "id": "mail",
                    "source": "Mail",
                    "kind": "mail",
                    "title": "Subject",
                    "body": "Hello",
                    "date": "2031-07-01",
                    "meta": {"complete": True},
                }
            ]
        )
        assert events(client, draft_for="mail")[-1]["draft"]
        assert sent[-1]["model"] == "example"
        assert sent[-1]["search"] is False
        assert events(client, draft_for="mail", model="gpt-6.1-terra", effort="high")[-1]["draft"]
        assert sent[-1]["model"] == "gpt-6.1-terra"
        assert sent[-1]["effort"] == "high"
        assert task(client.get("/v1/models"), "draft") == changed
        assert events(client, attach=["mail"])[-1]["type"] == "done"
        assert sent[-1]["search"] is True
        assert sent[-1]["model"] == "gpt-6.1-terra"
        for mode in ["studio", "auto"]:
            assert (
                client.post(
                    "/v1/chat", json={"question": "Hi", "mode": mode, "model": "example"}
                ).status_code
                == 422
            )
    with TestClient(make_app(tmp_path, KEY), headers={"Authorization": "Bearer " + KEY}) as client:
        assert task(client.get("/v1/models"), "draft") == changed


@pytest.mark.asyncio
async def test_codex_catalogue_handles_pages():
    from parallax.models.codex import catalogue

    async def rpc(_, method, params):
        assert method == "model/list" and params["includeHidden"] is False
        row = {
            "model": "example",
            "displayName": "Example",
            "inputModalities": ["text"],
            "hidden": False,
            "defaultReasoningEffort": "high",
            "supportedReasoningEfforts": [{"reasoningEffort": "high"}],
        }
        if params["cursor"] is None:
            return {
                "data": [{"hidden": True}, {**row, "inputModalities": ["image"]}],
                "nextCursor": "next",
            }
        assert params["cursor"] == "next"
        return {"data": [row], "nextCursor": None}

    assert await catalogue(rpc) == [
        {"id": "example", "name": "Example", "standard": "high", "efforts": ["high"]}
    ]


def test_codex_diagnostics_are_specific_and_sanitized():
    from parallax.models.codex import codex_error

    for code, expected in [
        ("unauthorized", "sign-in"),
        ("usageLimitExceeded", "usage limit"),
        ({"responseStreamDisconnected": {"httpStatusCode": 500}}, "disconnected"),
        ("private text", "couldn’t complete"),
    ]:
        message = str(
            codex_error(
                {
                    "codexErrorInfo": code,
                    "message": "private text",
                    "additionalDetails": "private text",
                }
            )
        )
        assert expected in message
        assert "private text" not in message


def test_web_search_does_not_change_provider_or_leak_usage(
    tmp_path, fake_model, monkeypatch, onboarded
):
    monkeypatch.setattr(metrics, "_models", set())

    async def runner(mode, question, prompt, **options):
        assert mode == "codex" and options["search"]
        assert options["base_instructions"] == ASSISTANT
        assert "maps.apple.com" in options["instructions"]
        assert json.loads(prompt) == {"request": question, "sources": [], "prior": []}
        yield {"type": "model", "label": "search-check"}
        if question.endswith("search"):
            yield {"type": "tool", "label": "Web search", "ref": "web", "state": "started"}
            yield {"type": "tool", "label": "Web search", "ref": "web", "state": "finished"}
        yield {"type": "delta", "text": "A result"}
        yield {"type": "usage", "input": 7}

    fake_model(runner)
    app = make_app(tmp_path, KEY)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as client:
        for question in ["ordinary", "search"]:
            reply = events(client, question=question, temporary=True)
            assert reply[-1]["type"] == "done"
            assert all(item["type"] != "usage" and "usage" not in item for item in reply)
    labels = {
        "task": "chat",
        "provider": "codex",
        "model": "search-check",
        "web_search": "true",
        "outcome": "success",
    }
    assert metrics.registry.get_sample_value("bok_model_requests_total", labels) == 2
    labels["kind"] = "input"
    assert metrics.registry.get_sample_value("bok_model_tokens_total", labels) == 14
