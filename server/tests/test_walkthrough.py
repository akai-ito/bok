import json
from contextlib import asynccontextmanager
from datetime import UTC, datetime
from uuid import uuid4
from xml.etree import ElementTree

import httpx
import pytest
from fastapi.testclient import TestClient

from parallax import api, learning, routing, setup, sources, steps, tools
from parallax.answers import Output


def test_collection_is_not_an_event(tmp_path, monkeypatch):
    xml = """<multistatus xmlns="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
    <response><href>/plans/</href><propstat><prop><c:calendar-data/></prop>
    <status>HTTP/1.1 404 Not Found</status></propstat></response></multistatus>"""
    cfg = {
        "apple_id": "a",
        "app_password": "p",
        "calendars": [{"id": "x", "url": "/plans/"}],
    }
    monkeypatch.setattr(learning.mail, "dav", lambda *a: (None, ElementTree.fromstring(xml)))
    assert list(learning.calendar(cfg, None)) == []
    xml = xml.replace("/plans/", "/plans/unreadable.ics")
    with pytest.raises(ValueError):
        list(learning.calendar(cfg, None))


def test_search_and_pair_cancel(tmp_path, monkeypatch):
    setup.auth.save(tmp_path / "setup.json", setup.DEFAULTS | {"complete": True})
    prompts = []

    async def respond(mode, task, prompt, **kwargs):
        prompts.append(prompt)
        yield {"type": "delta", "text": "Test only."}

    svc = api.make_app(tmp_path, "x" * 40, runner=respond)
    db = svc.state.store
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        row = sources.record("WhatsApp", "group", 123, datetime.now(UTC), "Group", "Party", False)
        db.put([row])
        assert client.get("/v1/messages/" + row["id"] + "/context").json()[0]["id"] == row["id"]
        assert client.delete("/v1/setup/icloud?cancel_only=true").status_code == 200
        monkeypatch.setattr(tools.mailbox, "configured", lambda home: ["gmail"])

        def failed(*args, **kwargs):
            raise OSError("private cause")

        monkeypatch.setattr(tools.tools_mail, "scan", failed)
        response = client.get("/v1/search?q=party&progressive=true&kind=attach")
        batches = [json.loads(line) for line in response.text.splitlines()]
        assert len(batches) == 2 and not batches[-1]["pending"] and batches[-1]["errors"]
        assert batches[-1]["items"][0]["id"] == row["id"] and "private cause" not in response.text


def test_useful_step_details():
    assert (
        steps.activity("shell", {"command": "curl -u secret https://example.org/?token=secret"})[
            "detail"
        ]
        == "curl · example.org"
    )
    item = steps.activity(
        "search_sources", {"query": "party", "source": "telegram"}, '{"items":[]}'
    )
    assert item == {"detail": "telegram · party", "outcome": "0 returned"}
    assert steps.activity("open_item", {}, '{"error":"Missing"}', False)["failed"]


async def test_ends_studio_empty_pagination(monkeypatch):
    calls = []

    class Actor:
        def instructions(self):
            return ""

        def catalog(self, studio):
            return []

        def call(self, name, args):
            calls.append(name)
            return '{"items":[],"next_offset":null}', None, True

    class Stream:
        def __init__(self, allow):
            self.allow = allow

        def raise_for_status(self):
            pass

        async def aiter_lines(self):
            data = {"content": "Done"}
            if self.allow:
                data = {
                    "tool_calls": [
                        {
                            "function": {
                                "name": "search_sources",
                                "arguments": {"query": "test", "offset": len(calls)},
                            }
                        }
                    ]
                }
            yield json.dumps(
                {"message": data, "done": True, "prompt_eval_count": 1, "eval_count": 1}
            )

    @asynccontextmanager
    async def stream(self, method, url, json):
        assert len(calls) < 3
        yield Stream("tools" in json)

    monkeypatch.setattr(httpx.AsyncClient, "stream", stream)
    events = [e async for e in routing.local("query", assistant=Actor())]
    assert calls == ["search_sources"]
    assert events[-1]["text"] == "Done" and any(e.get("ref") == "limit" for e in events)


def test_keep_valid_first_panel():
    answer = Output()
    answer.feed('<a2ui>root = Timeline("Pack",[{"label":"Soap"}])</a2ui>')
    answer.feed('<a2ui>root = HTML("oops")</a2ui>')
    events = list(answer.close())
    assert answer.panel and events[-1]["type"] == "notice"


def test_personal_quote_daily_and_manual(tmp_path):
    prompts = []

    async def choose(mode, query, prompt, **options):
        prompts.append(prompt)
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "text": "Sample reading number " + str(len(prompts)),
                    "author": f"Test {len(prompts)}",
                    "source": "Example source",
                    "reason": "Connects to your current work.",
                }
            ),
        }

    svc = api.make_app(tmp_path, "x" * 40, runner=choose)
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        assert client.get("/v1/quote").status_code == 409
        assert not prompts
        setup.auth.save(tmp_path / "setup.json", setup.DEFAULTS | {"complete": True})
        db = svc.state.store
        db.begin("test", "thread", "I like fieldwork")
        db.finish("test", "Great", {"status": "complete"})
        before = client.get("/v1/quote").json()
        assert client.get("/v1/quote").json() == before and len(prompts) == 1
        assert "fieldwork" in prompts[0]
        after = client.post("/v1/quote", json={}).json()
        assert before["text"] in prompts[-1] and after["text"] != before["text"]
        assert client.get("/v1/quote").json() == after


def test_keep_first_topic_and_respect_rename(tmp_path):
    db = api.Store(tmp_path)
    thread = str(uuid4())
    question = "What do you know about film archives? Tell me everything!"
    other = "Can you also look in my notebook?"
    for item in [question, other]:
        turn = str(uuid4())
        db.begin(turn, thread, item)
        db.finish(turn, "Here it is.", {"status": "complete"}, title=item)
    assert db.recent_chats(1)[0]["title"] == "Film archives"
    db.edit_chat(thread, title=other)
    db.edit_chat(thread, title=question)
    assert api.Store(tmp_path).recent_chats(1)[0]["title"] == question


def test_mail_review_only_shows_owner_outcomes(tmp_path):
    svc = api.make_app(tmp_path, "x" * 40)
    db = svc.state.store
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
        log = {
            "exchange": {
                "new": [
                    {
                        "title": "Workshop",
                        "kind": "mail",
                        "source": "Mailbox",
                        "body": "no raw content",
                    }
                ]
            },
            "actions": [
                {
                    "name": "change_mail",
                    "ok": True,
                    "arguments": {"read": True, "destination": "trash"},
                },
                {"name": "save_draft", "ok": False, "arguments": {"body": "private"}},
            ],
        }
        conn.execute(
            "INSERT INTO attention VALUES('key','moved','now','complete',?,NULL)",
            (json.dumps(log),),
        )
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as c:
        response = c.get("/v1/mail/activity")
        assert "private" not in response.text and "no raw content" not in response.text
        data = response.json()
        assert data["enabled"] and data["reviews"][0]["actions"] == [
            "Marked read",
            "Moved to trash",
            "Couldn’t verify a mailbox action",
        ]


def test_notebook_groups_journals_and_searches_beyond_preview(tmp_path):
    root = tmp_path / "memory"
    (root / "journal").mkdir(parents=True)
    (root / "journal" / "entry.md").write_text(
        "# A note\n\n" + "Earlier. " * 120 + "Late evidence."
    )
    (root / "short.md").write_text("# Current\n\nToday")
    svc = api.make_app(tmp_path, "x" * 40)
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as c:
        assert {p["folder"] for p in c.get("/v1/memory/pages").json()} == {"", "journal"}
        [entry] = c.get("/v1/memory/pages", params={"q": "late evidence"}).json()
        assert entry["title"] == "A note" and "Late evidence" in entry["preview"]


def test_home_preview_shows_the_update_not_a_follow_up(tmp_path):
    svc = api.make_app(tmp_path, "x" * 40)
    db = svc.state.store
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('updates.thread','news')")
    db.begin("first", "news", "Assistant Updates")
    db.finish("first", "A draft is ready", {"status": "complete", "update": True})
    db.begin("second", "news", "Another question")
    db.finish("second", "Private answer", {"status": "complete"})
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        assert client.get("/v1/home").json()["update"]["body"] == "A draft is ready"


def test_invalid_daily_selection_retries_once_and_preserves_prior(tmp_path):
    calls = []

    async def choose(*args, **kwargs):
        calls.append(1)
        yield {
            "type": "delta",
            "text": "invalid"
            if len(calls) != 2
            else json.dumps(
                {"text": "First choice", "author": "Author", "source": "Book", "reason": "Relevant"}
            ),
        }

    svc = api.make_app(tmp_path, "x" * 40, runner=choose)
    setup.auth.save(tmp_path / "setup.json", setup.DEFAULTS | {"complete": True})
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        first = client.get("/v1/quote").json()
        assert first["text"] == "First choice"
        assert client.post("/v1/quote", json={}).status_code == 502
        assert client.get("/v1/quote").json() == first and len(calls) == 4
