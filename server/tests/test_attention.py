import json
from datetime import UTC, datetime, timedelta
from unittest.mock import AsyncMock
from zoneinfo import ZoneInfo

import pytest

from parallax import attention as a
from parallax import audit, mailbox, setup, sources, tools
from parallax.store import Store

ZONE = ZoneInfo("UTC")


def message(i, text, channel="group", mine=False):
    return sources.record(
        "WhatsApp",
        channel,
        i,
        datetime(2026, 1, 1, tzinfo=UTC) + timedelta(minutes=i),
        "Group",
        text,
        mine,
    )


def enabled(home, **settings):
    db = Store(home)
    setup.auth.save(
        home / "setup.json", setup.DEFAULTS | {"complete": True, "background": True} | settings
    )
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    return db


def age(db, seconds=15):
    with db.db() as c:
        c.execute(
            "UPDATE attention SET created=? WHERE status='pending'",
            ((datetime.now(UTC) - timedelta(seconds=seconds)).isoformat(),),
        )


def logs(db):
    with db.db() as c:
        return [
            json.loads(r[0])
            for r in c.execute("SELECT summary FROM attention WHERE summary IS NOT NULL")
        ]


async def test_burst_quoted_speaker_and_shadow_no_veto(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    original = message(1, "Dinner at seven?")
    original["meta"]["speaker"] = "Alex"
    db.put([original, message(2, "Unrelated", "other"), message(80, "Future")], insert_only=True)
    db.put([message(i, "More context") for i in range(3, 46)], insert_only=True)
    current = message(50, "Yeah, sure", mine=True)
    current["meta"]["reply"] = original["id"]
    db.put([current], live=True)
    db.put([current, message(51, "See you there")], live=True)
    assert not await a.step(tmp_path, db, ZONE)
    age(db)

    async def classify(db, state):
        assert state["new"][0]["speaker"] == "me"
        assert state["new"][0]["in_reply_to"] == {"speaker": "Alex", "text": "Dinner at seven?"}
        assert len(state["earlier"]) == 32
        return {"attention": {"choice": "no", "confidence": 1}}

    async def generate(db, mode, prompt, actor, **kwargs):
        assert mode == "studio" and "Dinner at seven?" in prompt and "See you there" in prompt
        assert "Unrelated" not in prompt and "Future" not in prompt
        return "Update"

    monkeypatch.setattr(a, "classify", classify)
    monkeypatch.setattr(a, "generate", generate)
    assert await a.step(tmp_path, db, ZONE)
    assert not await a.step(tmp_path, db, ZONE)
    assert logs(db)[0]["shadow"]["attention"]["choice"] == "no"
    assert logs(db)[0]["count"] == 2 and db.recent_chats(1)[0]["title"] == "Assistant Updates"
    assert not (tmp_path / "audits").exists()
    monkeypatch.setattr(audit, "generate", AsyncMock(return_value="Complete."))
    report = await audit.review(tmp_path, db, 7)
    assert "Complete." in report.read_text() and report.stat().st_mode & 0o077 == 0


async def test_shadow_fault_does_not_hide_actions_or_block_chat(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    db.put([message(1, "Hello")], live=True)
    age(db, 61)
    db.put([message(2, "Hey")], live=True)
    monkeypatch.setattr(a, "classify", AsyncMock(side_effect=TimeoutError()))
    monkeypatch.setattr(a, "generate", AsyncMock(return_value="QUIET"))
    assert await a.step(tmp_path, db, ZONE)
    assert logs(db)[0]["shadow"]["error"] == "TimeoutError"
    assert not db.recent_chats(1)


async def test_no_replay_or_implicit_upload(tmp_path):
    db = Store(tmp_path)
    db.put([message(1, "Before opt in")], live=True)
    enabled(tmp_path)
    db.put([message(2, "Historical")], insert_only=True)
    db.put([message(3, "Old")], live=True)
    db.put([message(3, "Edited")])
    age(db)
    assert await a.step(tmp_path, db, ZONE)
    assert not await a.step(tmp_path, db, ZONE)
    assert not logs(db)


async def test_interrupted_work_never_reruns(tmp_path):
    db = enabled(tmp_path)
    db.put([message(1, "Hi")], live=True)
    age(db)
    assert a.claim(db)
    a.recover(db)
    assert not await a.step(tmp_path, db, ZONE)
    assert db.recent_chats(1)


async def test_failure_visible(tmp_path, monkeypatch):
    db = enabled(tmp_path, messaging_shadow=False)
    db.put([message(1, "Private")], live=True)
    age(db)
    monkeypatch.setattr(a, "generate", AsyncMock(side_effect=RuntimeError("Private detail")))
    assert await a.step(tmp_path, db, ZONE)
    assert logs(db)[0]["error"] == "RuntimeError"
    assert "Private" not in db.history(db.recent_chats(1)[0]["id"])[0]["answer"]


@pytest.mark.parametrize("sent,enabled_changes", [(True, True), (False, False), (False, True)])
async def test_mail_always_runs_without_classifier(tmp_path, monkeypatch, sent, enabled_changes):
    db = enabled(tmp_path)
    row = message(1, "Confirmation", mine=sent)
    row["kind"] = "mail"
    row["meta"].update(provider="gmail", account="example", address="abc@example.invalid")
    db.put([row], live=True)
    monkeypatch.setattr(tools, "fetch", lambda *a, **kw: row)
    monkeypatch.setattr(mailbox, "account", lambda *a: {"allow_changes": enabled_changes})
    monkeypatch.setattr(a.subscriptions, "blocked", lambda *a: True)
    calls = []
    monkeypatch.setattr(tools, "execute", lambda h, d, name, args: calls.append(args))
    generate = AsyncMock(return_value="QUIET")
    monkeypatch.setattr(a, "generate", generate)
    monkeypatch.setattr(a, "classify", AsyncMock())
    assert await a.step(tmp_path, db, ZONE)
    assert generate.call_args.args[1] == "codex"
    assert not a.classify.called
    assert calls == (
        [{"id": row["id"], "read": True, "destination": "trash"}]
        if enabled_changes and not sent
        else []
    )
