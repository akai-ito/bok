from datetime import UTC, datetime, timedelta
from zoneinfo import ZoneInfo

import pytest

from parallax import attention as a
from parallax import audit, sources
from parallax.store import Store


def answers(**overrides):
    return {
        k: {"choice": v, "confidence": 0.98}
        for k, v in dict(
            {"calendar": "no", "contact": "no", "importance": "normal", "complexity": "simple"},
            **overrides,
        ).items()
    }


def test_routes():
    assert a.route(answers()) == "none"
    assert a.route(answers(calendar="yes")) == "studio"
    assert a.route(answers(contact="yes", importance="high")) == "codex"
    assert a.route(answers(complexity="complex")) == "codex"
    uncertain = answers()
    uncertain["calendar"]["confidence"] = 0.4
    assert a.route(uncertain) == "codex"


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


def enabled(home):
    db = Store(home)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    return db


async def test_context_audit_and_isolation(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    original = message(1, "Dinner at seven?")
    db.put([original, message(2, "Unrelated", "other"), message(24, "Future")], insert_only=True)
    db.put([message(i, "More context") for i in range(3, 21)], insert_only=True)
    current = message(22, "Yeah, sure", mine=True)
    current["meta"]["reply"] = original["id"]
    db.put([current], live=True)
    db.put([current], live=True)
    modes = []

    async def classify(db, state, mail):
        assert not mail
        assert state["new"]["speaker"] == "me"
        assert state["earlier"][0]["text"] == "Dinner at seven?"
        assert len(state["earlier"]) == 17
        assert all(x["text"] not in ("Unrelated", "Future") for x in state["earlier"])
        return answers(calendar="yes")

    async def generate(db, mode, prompt):
        modes.append(mode)
        assert "Yeah, sure" in prompt and "Dinner at seven?" in prompt
        if mode == "codex":
            assert "proposals" in prompt and "review" in prompt
            return "Review complete."
        return '{"proposals":[{"action":"create","description":"Dinner at seven","confirmed":true,"evidence":"Yeah, sure"}]}'

    monkeypatch.setattr(a, "classify", classify)
    monkeypatch.setattr(a, "generate", generate)
    monkeypatch.setattr(audit, "generate", generate)
    assert await a.step(tmp_path, db, ZoneInfo("UTC"))
    assert not await a.step(tmp_path, db, ZoneInfo("UTC"))
    assert modes == ["studio"]
    assert db.recent_chats(1)[0]["title"] == "Assistant Updates"
    assert not (tmp_path / "audits").exists()
    report = await audit.review(tmp_path, db, 7)
    assert modes == ["studio", "codex"]
    assert "Review complete." in report.read_text() and report.stat().st_mode & 0o077 == 0


async def test_no_replay_or_implicit_upload(tmp_path):
    db = Store(tmp_path)
    db.put([message(1, "Before opt in")], live=True)
    enabled(tmp_path)
    db.put([message(2, "Historical")], insert_only=True)
    db.put([message(3, "Old")], live=True)
    db.put([message(3, "Edited")])
    assert await a.step(tmp_path, db, ZoneInfo("UTC"))
    assert not await a.step(tmp_path, db, ZoneInfo("UTC"))
    assert await audit.review(tmp_path, db, 7) is None


async def test_invalid_proposals_blocked(monkeypatch):
    async def generate(*args):
        return '{"proposals":[{"action":"trash","description":"Junk","confirmed":true,"evidence":"hello"}]}'

    monkeypatch.setattr(a, "generate", generate)
    with pytest.raises(a.ModelError, match="inbox"):
        await a.propose(None, {}, answers(), "studio")
    with pytest.raises(a.ModelError, match="evidence"):
        await a.propose(
            None,
            {"earlier": [], "new": {"text": "no", "title": "sample"}},
            answers(triage="trash"),
            "studio",
        )


async def test_classification_uses_keyed_decider_without_mail_access(tmp_path, monkeypatch):
    from parallax import routing

    db = enabled(tmp_path)
    monkeypatch.setattr(routing, "STUDIO", "http://localhost")

    class Reply:
        def raise_for_status(self):
            pass

        def json(self):
            return {
                "answers": answers(contact="yes"),
                "usage": {"input_tokens": 30, "output_tokens": 3},
            }

    async def post(self, url, json):
        assert url == "http://localhost/v1/systemone"
        assert set(json["questions"]) == {"calendar", "contact", "importance", "complexity"}
        assert json["state"]["new"]["text"] == "Thanks!"
        return Reply()

    monkeypatch.setattr(a.httpx.AsyncClient, "post", post)
    res = await a.classify(db, {"new": {"text": "Thanks!"}}, False)
    assert a.route(res) == "studio"
    assert db.totals()[0]["inputs"] == 30


async def test_restart_retries_only_before_actions(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    first, second, third = [message(i, "Entry " + str(i)) for i in range(3)]
    db.put([first, second, third], live=True)
    with db.db() as conn:
        conn.execute("UPDATE attention SET status='working' WHERE record=?", (first["id"],))
        conn.execute("UPDATE attention SET status='applying' WHERE record=?", (second["id"],))
    seen = []

    async def classify(db, state, mail):
        seen.append(state["new"]["text"])
        return answers()

    monkeypatch.setattr(a, "classify", classify)
    db = Store(tmp_path)
    a.recover(db)
    a.recover(db)
    while await a.step(tmp_path, db, ZoneInfo("UTC")):
        pass
    assert seen == ["Entry 0", "Entry 2"]
    with db.db() as conn:
        assert (
            conn.execute("SELECT count(*) FROM attention WHERE status='interrupted'").fetchone()[0]
            == 1
        )
        assert (
            conn.execute("SELECT count(*) FROM turns WHERE answer LIKE 'Interrupted%'").fetchone()[
                0
            ]
            == 1
        )


async def test_worker_failure_is_visible(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    db.put([message(2, "Example")], live=True)

    async def classify(*args):
        raise a.ModelError("failure")

    monkeypatch.setattr(a, "classify", classify)
    with pytest.raises(a.ModelError):
        await a.step(tmp_path, db, ZoneInfo("UTC"))
    with db.db() as conn:
        assert (
            conn.execute("SELECT answer FROM turns").fetchone()[0].startswith("Processing stopped")
        )
