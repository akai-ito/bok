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
    assert a.route(answers(complexity="complex")) == "none"
    assert a.route(answers(calendar="yes", complexity="complex")) == "codex"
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


def test_reply_target_is_explicit_and_only_exact_assent_can_ground_a_plan(tmp_path):
    from parallax.evidence import grounded

    db = Store(tmp_path)
    options = [
        message(1, "Dinner tomorrow 7 pm to 8 pm?"),
        message(2, "Call tomorrow 8 pm to 9 pm?"),
    ]
    reply = message(3, "Yeah, sure", mine=True)
    db.put([*options, reply])

    def state(i):
        reply["meta"]["reply"] = options[i]["id"]
        return a.context(reply, a.prior_messages(db, reply), ZoneInfo("UTC"))

    p = a.Proposal(
        action="create",
        title="Dinner",
        start="2026-01-02T19:00:00Z",
        end="2026-01-02T20:00:00Z",
        evidence=options[0]["body"],
        description="Confirmed",
        confirmed=True,
    )
    assert state(0)["new"]["reply_to"] == 0 and state(1)["new"]["reply_to"] == 1
    assert grounded(p, state(0)) and not grounded(p, state(1))
    p.start = "2026-05-02T19:00:00Z"
    assert not grounded(p, state(0))
    p.evidence = "Yeah, sure"
    assert not grounded(p, state(0))


@pytest.mark.parametrize(
    "text",
    [
        "Dinner cancellation policy for 2031-02-03 19:00",
        "Dinner confirmed for 2031-02-03 19:00. Training cancelled",
        "Dinner cancelled 2031-02-03T19:00:00-05:00",
    ],
)
def test_unsupported_cancellation(text):
    from parallax.evidence import grounded

    p = a.Proposal(
        action="cancel",
        title="Dinner",
        previous_start="2031-02-03T19:00:00Z",
        evidence=text,
        description="Cancelled",
        confirmed=True,
    )
    assert not grounded(
        p, {"new": {"text": text, "date": "2031-01-01T07:00:00Z"}, "timezone": "UTC"}
    )


def test_reschedule_keeps_destination_date_and_time_together():
    from parallax.evidence import grounded

    text = "Dinner moved from 2031-02-03 19:00 to 2031-02-04 20:00 to 21:00"
    state = {"new": {"text": text, "date": "2031-02-01T12:00:00Z"}, "timezone": "UTC"}
    p = a.Proposal(
        action="reschedule",
        title="Dinner",
        previous_start="2031-02-03T19:00:00Z",
        start="2031-02-04T20:00:00Z",
        end="2031-02-04T21:00:00Z",
        confirmed=True,
        evidence=text,
        description="Move dinner",
    )
    assert grounded(p, state)
    p.start = "2031-02-03T20:00:00Z"
    assert not grounded(p, state)


@pytest.mark.parametrize(
    "disabled", ["allow_changes", "auto_triage", "auto_lists", "important", None]
)
async def test_blocked_sender_still_respects_settings(tmp_path, monkeypatch, disabled):
    db = enabled(tmp_path)
    item = message(2, "Hello")
    item.update(kind="mail", source="Mail", meta={"provider": "gmail", "outgoing": False})
    db.put([item], live=True)
    moved = []
    cfg = {k: k != disabled for k in ("allow_changes", "auto_triage", "auto_lists")}

    async def classify(*args):
        return answers(triage="trash", importance="high" if disabled == "important" else "normal")

    monkeypatch.setattr(a, "classify", classify)
    monkeypatch.setattr(a.mailbox, "account", lambda *args: cfg)
    monkeypatch.setattr(a.subscriptions, "blocked", lambda *args: True)
    monkeypatch.setattr(a, "bin_blocked", lambda *args: moved.append(1))
    assert await a.step(tmp_path, db, ZoneInfo("UTC"))
    assert bool(moved) == (disabled is None)
