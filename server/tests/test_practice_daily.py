"""Synthetic Studio responses only. No public connector or real account."""

import asyncio
import json
from datetime import date, timedelta

import pytest
from fastapi.testclient import TestClient

from parallax import practice_daily as daily
from parallax import routing, setup
from parallax.api import make_app
from parallax.engine import ModelError
from parallax.store import Store

KEY = "P" * 46
PATH = "/v1/practice/suggestions"


def card(item, phrase):
    return {
        "item": item,
        "phrase": phrase,
        "meaning": "Brief and clear.",
        "thought": "It says a lot in very few words.",
        "clue": "All the important details remain.",
        "alternatives": [
            {"phrase": "terse", "meaning": "Brief but perhaps abrupt."},
            {"phrase": "vague", "meaning": "Lacking detail."},
        ],
        "example": f"The report was {phrase}.",
        "challenge": "Describe an effective one-page report.",
    }


def record(key, kind="saved", **meta):
    return {
        "id": key,
        "kind": kind,
        "title": "A short story",
        "body": f"Several hands helped make the work feel lighter. {key}",
        "source": "Example",
        "date": "2026-01-01",
        "meta": meta,
    }


@pytest.fixture
def db(tmp_path, monkeypatch):
    monkeypatch.setattr(routing, "STUDIO", "https://example.invalid")
    setup.auth.save(tmp_path / "setup.json", {"complete": True, "background": True})
    return Store(tmp_path)


def fill(db):
    for i in range(12):
        db.begin(str(i), str(i), f"Could you help me express this idea {i} more naturally?")
        db.finish(str(i), "An answer", {"status": "complete"})
    db.put([record(f"example-{i}") for i in range(12)])


async def test_private_daily_batch_and_auth(tmp_path, db):
    fill(db)
    calls = []

    async def run(mode, _, prompt, **options):
        assert options["effort"] == "off"
        assert mode == "studio" and options["structured"] and not options["search"]
        assert options["model"] == routing.LOCAL and options.get("assistant") is None
        request = json.loads(prompt.removeprefix(daily.PROMPT))
        assert len(request["items"]) == 6
        assert {x["source"] for x in request["items"]} == {"questions", "reading"}
        n = len(calls)
        progress = daily.overview(db)
        assert progress["status"] == "preparing" and len(progress["suggestions"]) == n * 4
        if n:
            assert "word 0 0" in request["avoid"]
        calls.append(request)
        cards = [card(i, f"word {n} {i}") for i in range(4)]
        yield {"type": "delta", "text": json.dumps({"cards": cards})}

    with TestClient(make_app(tmp_path, KEY, runner=run)) as client:
        assert client.get(PATH).status_code == 401
        assert client.post(PATH, json={"enabled": False}).status_code == 401
        client.headers.update({"Authorization": "Bearer " + KEY})
        assert client.get(PATH).json() == {
            "status": "waiting",
            "day": None,
            "suggestions": [],
            "enabled": True,
        }
        assert not calls
        await asyncio.gather(daily.prepare(db, run), daily.prepare(db, run))
        await daily.prepare(Store(tmp_path), run)
        ready = client.get(PATH)
        assert ready.headers["cache-control"] == "no-store"
        assert len(calls) == 3
        status = ready.json()
        assert status["status"] == "ready" and status["day"] == daily.today(db).isoformat()
        assert len(status["suggestions"]) == 10
        for item in status["suggestions"]:
            assert item["day"] == status["day"] and "item" not in item["card"]
        assert client.post(PATH, json={"enabled": 1}).status_code == 422
        disabled = client.post(PATH, json={"enabled": False}).json()
        assert not disabled["enabled"] and disabled["suggestions"] == []
        assert disabled["status"] == "disabled"
        assert client.post(PATH, json={"enabled": True}).json() == status
        await daily.prepare(db, run)
        assert len(calls) == 3
    with db.db() as conn:
        snapshot = conn.execute(
            "SELECT value FROM preferences WHERE key='practice.batch'"
        ).fetchone()[0]
        assert "Several hands" not in snapshot and "Could you help" not in snapshot
        assert not conn.execute("SELECT 1 FROM attention").fetchall()
        assert conn.execute("SELECT count(*) FROM turns").fetchone()[0] == 12


async def test_daily_sources_and_privacy(db):
    db.put(
        [
            record("allowed"),
            record("also-allowed", "discovery"),
            record("not-mail", "mail"),
            record("not-chat", "message"),
            record("not-copy", origin="not-mail"),
            record("not-provider", provider="example"),
            record("not-source", **{"from": "Telegram"}),
            record("not-origin", origin="not-chat"),
            record("not-restricted", restricted=True),
            record("not-hidden", "discovery", reading="hidden"),
            record("not-dismissed", "discovery", state="dismissed"),
            record("not-passcode"),
            record("not-12345"),
        ]
    )
    for key, fields in [
        ("draft", {"draft": "test"}),
        ("assistant", {"update": True}),
        ("ordinary", {}),
    ]:
        db.begin(key, key, "What can you tell me about " + key)
        db.finish(key, "private text", {"status": "complete", **fields})
    db.begin("unfinished", "unfinished", "Question still being answered")
    db.begin("archived", "archived", "An old question in an archived thread")
    db.finish("archived", "unused", {"status": "complete"})
    with db.db() as conn:
        conn.execute("UPDATE chats SET archived=1 WHERE id='archived'")
    sources = daily.excerpts(db)
    assert len(sources) == 3
    sample = str(sources)
    assert "ordinary" in sample and "also-allowed" in sample
    assert "not-" not in sample and "private text" not in sample


async def test_keep_individually_valid_cards_and_continue_after_bad_data(db):
    fill(db)
    calls = []

    async def run(mode, _, prompt, **options):
        calls.append(prompt)
        if len(calls) == 1:
            yield {"type": "delta", "text": "{invalid"}
        elif len(calls) == 2:
            cards = [
                card(0, "Concise"),
                card(1, "concise"),
                card(0, "duplicate source"),
                card(99, "invented"),
                card(2, "afterthought"),
                card(2, "wrong") | {"example": "Answer absent."},
                card(3, "private") | {"clue": "number 12345"},
                card(4, "unsafe") | {"meaning": "Check https://example.invalid"},
                None,
                card(5, "lucid"),
            ]
            yield {"type": "delta", "text": "```json\n" + json.dumps({"cards": cards}) + "\n```"}
        else:
            raise ModelError("Do not expose this exception")

    await daily.prepare(db, run)
    await daily.prepare(db, run)
    state = daily.overview(db)
    assert state["status"] == "ready"
    assert len(calls) == daily.CALLS
    assert [x["card"]["phrase"] for x in state["suggestions"]] == ["Concise", "lucid"]
    assert "Do not expose" not in str(state)
    with db.db() as conn:
        assert dict(conn.execute("SELECT outcome,calls FROM usage WHERE engine='studio'")) == {
            "success": 1,
            "error": 3,
        }


async def test_no_provider_fallback_and_no_calls_without_material(db, tmp_path, monkeypatch):
    calls = []

    async def run(mode, _, prompt, **options):
        calls.append(mode)
        yield {"type": "delta", "text": "not json"}

    daily.overview(db, False)
    await daily.prepare(db, run)
    assert daily.overview(db)["status"] == "disabled"
    daily.overview(db, True)
    setup.auth.save(tmp_path / "setup.json", {"complete": True, "background": False})
    await daily.prepare(db, run)
    assert daily.overview(db)["status"] == "disabled"
    setup.auth.save(tmp_path / "setup.json", {"complete": True, "background": True})
    with monkeypatch.context() as ctx:
        ctx.setattr(routing, "STUDIO", "")
        await daily.prepare(db, run)
        assert daily.overview(db)["status"] == "disabled"
    await daily.prepare(db, run)
    assert daily.overview(db)["status"] == "empty" and not calls
    fill(db)
    monkeypatch.setattr(daily, "time", lambda: 4_000_000_000)
    await daily.prepare(db, run)
    await daily.prepare(db, run)
    assert calls == ["studio"] * 4
    assert daily.overview(db)["status"] == "error"


async def test_day_change_and_disabling_during_generation(db, monkeypatch):
    fill(db)
    day = date(2026, 1, 1)
    monkeypatch.setattr(daily, "today", lambda _: day)
    calls = []

    async def run(mode, _, prompt, **options):
        request = json.loads(prompt.removeprefix(daily.PROMPT))
        if day.day > 1:
            assert "day 1" in request["avoid"]
        if day.day == 5:
            daily.overview(db, False)
        calls.append(day)
        yield {"type": "delta", "text": json.dumps({"cards": [card(1, f"day {day.day}")]})}

    for _ in range(4):
        await daily.prepare(db, run)
        days = [x["day"] for x in daily.overview(db)["suggestions"]]
        assert days == [
            (day - timedelta(days=i)).isoformat() for i in range(min(day.day, daily.DAYS))
        ]
        day += timedelta(days=1)
    await daily.prepare(db, run)
    assert calls.count(day) == 1
    assert daily.overview(db)["suggestions"] == []
    assert day.isoformat() not in {x["day"] for x in daily.overview(db, True)["suggestions"]}


async def test_phone_closed_worker_then_cancel_and_recover(db, monkeypatch):
    fill(db)
    started = asyncio.Event()
    wait = asyncio.Event()
    clock = 1000
    monkeypatch.setattr(daily, "time", lambda: clock)
    calls = []

    async def run(*args, **kwargs):
        calls.append(1)
        if len(calls) == 2:
            started.set()
            await wait.wait()
        yield {"type": "delta", "text": json.dumps({"cards": [card(0, f"phrase {len(calls)}")]})}

    monkeypatch.setattr(routing, "run", run)
    job = asyncio.create_task(daily.worker(db))
    try:
        await asyncio.wait_for(started.wait(), timeout=2)
    finally:
        job.cancel()
        await asyncio.gather(job, return_exceptions=True)
    assert len(daily.overview(db)["suggestions"]) == 1
    await daily.prepare(db, run)
    assert len(calls) == 2
    clock += 301
    await daily.prepare(db, run)
    await daily.prepare(db, run)
    assert len(calls) == daily.CALLS
    state = daily.overview(db)
    assert state["status"] == "ready"
    assert [x["card"]["phrase"] for x in state["suggestions"]] == [
        "phrase 1",
        "phrase 3",
        "phrase 4",
    ]


async def test_quick_toggle_rejects_previous_response(db):
    fill(db)
    calls = []

    async def run(*args, **kwargs):
        calls.append(1)
        if len(calls) == 1:
            daily.overview(db, False)
            assert daily.overview(db, True)["status"] == "waiting"
        yield {"type": "delta", "text": json.dumps({"cards": [card(0, f"phrase {len(calls)}")]})}

    await daily.prepare(db, run)
    assert len(calls) == 1
    assert daily.overview(db)["suggestions"] == []
    await daily.prepare(db, run)
    assert len(calls) == daily.CALLS
    assert [x["card"]["phrase"] for x in daily.overview(db)["suggestions"]] == [
        "phrase 2",
        "phrase 3",
        "phrase 4",
    ]
