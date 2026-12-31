import json
from datetime import UTC, datetime, timedelta
from unittest.mock import AsyncMock
from zoneinfo import ZoneInfo

import httpx
import pytest

from parallax import attention as a
from parallax import audit, mailbox, models, setup, sources, tools
from parallax.models import Model, Task, metrics, routing, studio
from parallax.prompts import BACKGROUND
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

    async def classify(state):
        assert state["new"][0]["speaker"] == "me"
        assert state["new"][0]["in_reply_to"] == {"speaker": "Alex", "text": "Dinner at seven?"}
        assert len(state["earlier"]) == 32
        return {"attention": {"choice": "no", "confidence": 1}}

    generate = AsyncMock(return_value="Update")
    monkeypatch.setattr(a, "classify", classify)
    monkeypatch.setattr(models, "generate", generate)
    assert await a.step(tmp_path, db, ZONE)
    assert not await a.step(tmp_path, db, ZONE)
    options = generate.await_args.kwargs
    assert options["task"] == Task.MESSAGE_REVIEW
    assert (
        options["model"].provider == models.Provider.STUDIO
        and options["model"].name == studio.LOCAL
    )
    assert options["tools"].background and not options["web_search"]
    assert options["base_instructions"] == BACKGROUND
    assert "QUIET" in options["instructions"] and "SHOW_ORIGINAL" not in options["instructions"]
    assert "Dinner at seven?" not in options["instructions"]
    assert "Dinner at seven?" in options["input"] and "See you there" in options["input"]
    assert "Unrelated" not in options["input"] and "Future" not in options["input"]
    assert json.loads(options["input"])["exchange"] == logs(db)[0]["exchange"]
    assert logs(db)[0]["shadow"]["attention"]["choice"] == "no"
    assert logs(db)[0]["count"] == 2 and db.recent_chats(1)[0]["title"] == "Assistant Updates"
    assert not (tmp_path / "audits").exists()
    db.model_preferences("chat", "audit-test")
    review = AsyncMock(return_value="Complete.")
    monkeypatch.setattr(models, "generate", review)
    report = await audit.review(tmp_path, db, 7)
    options = review.await_args.kwargs
    assert options["task"] == Task.AUDIT and options["model"] == Model.codex("audit-test")
    assert not options.get("tools") and not options.get("web_search")
    assert options["base_instructions"] == BACKGROUND
    assert (
        "identifiers" in options["instructions"]
        and "Dinner at seven?" not in options["instructions"]
    )
    assert json.loads(options["input"]) == {"1": logs(db)[0] | {"status": "complete"}}
    assert "Complete." in report.read_text() and report.stat().st_mode & 0o077 == 0


async def test_shadow_fault_does_not_hide_actions_or_block_chat(tmp_path, monkeypatch):
    db = enabled(tmp_path)
    db.put([message(1, "Hello")], live=True)
    age(db, 61)
    db.put([message(2, "Hey")], live=True)
    monkeypatch.setattr(a, "classify", AsyncMock(side_effect=TimeoutError()))
    monkeypatch.setattr(models, "generate", AsyncMock(return_value="QUIET"))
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
    monkeypatch.setattr(models, "generate", AsyncMock(side_effect=RuntimeError("Private detail")))
    assert await a.step(tmp_path, db, ZONE)
    assert logs(db)[0]["error"] == "RuntimeError"
    assert "Private" not in db.history(db.recent_chats(1)[0]["id"])[0]["answer"]


@pytest.mark.parametrize("sent,enabled_changes", [(True, True), (False, False), (False, True)])
async def test_mail_always_runs_without_classifier(tmp_path, monkeypatch, sent, enabled_changes):
    db = enabled(tmp_path, background_full=True)
    row = message(1, "Confirmation", mine=sent)
    row["kind"] = "mail"
    row["meta"].update(provider="gmail", account="example", address="abc@example.invalid")
    db.put([row], live=True)
    monkeypatch.setattr(tools, "fetch", lambda *a, **kw: row)
    monkeypatch.setattr(mailbox, "account", lambda *a: {"allow_changes": enabled_changes})
    monkeypatch.setattr(a.subscriptions, "blocked", lambda *a: True)
    calls = []
    monkeypatch.setattr(tools, "execute", lambda h, d, name, args: calls.append(args))
    db.model_preferences("mail", "mail-test")
    generate = AsyncMock(return_value="QUIET")
    monkeypatch.setattr(models, "generate", generate)
    monkeypatch.setattr(a, "classify", AsyncMock())
    assert await a.step(tmp_path, db, ZONE)
    options = generate.await_args.kwargs
    assert options["task"] == Task.MAIL_REVIEW and options["model"] == Model.codex("mail-test")
    assert options["tools"].background and options["web_search"]
    assert options["tools"].full
    assert options["base_instructions"] == BACKGROUND
    instructions = options["instructions"]
    assert "SHOW_ORIGINAL" in instructions and "QUIET_NOTE" in instructions
    assert "Confirmation" not in instructions and row["id"] not in instructions
    data = json.loads(options["input"])
    if sent:
        assert "blocked_actions" not in data and "blocked_actions" not in instructions
    else:
        assert "blocked_actions" in instructions
        assert data["blocked_actions"] == options["tools"].log
    assert not a.classify.called
    assert calls == (
        [{"id": row["id"], "read": True, "destination": "trash"}]
        if enabled_changes and not sent
        else []
    )


async def test_mail_topic_is_current_private_and_original_is_not_a_model_excerpt(
    tmp_path, monkeypatch
):
    from pathlib import Path
    from unittest.mock import Mock

    from parallax import memory

    db = enabled(tmp_path, mail_shadow=True)
    topic = Path("topics/mail.md")
    root = tmp_path / "memory"
    (root / topic.parent).mkdir(parents=True)
    (root / topic).write_text("# Mail\n\nShow notices in full.")
    key = memory.key(topic)
    assert a.owner_notes(tmp_path, db, "mail")["mail"] == "Show notices in full."
    memory.edit(
        tmp_path, "Mail", "Show replies in full.", key, memory.read(tmp_path, key)["revision"]
    )
    assert "mail" not in a.owner_notes(tmp_path, db, "messaging")

    item = message(1, "Old preview")
    item["kind"] = "mail"
    item["meta"].update(provider="gmail", address="example@example.org", account="example")
    db.put([item], live=True)
    original = "From Example\n\n" + "Long text " * 4500 + "\n```\nFinal paragraph"
    verified = item | {
        "title": "Current subject",
        "body": original,
        "meta": item["meta"] | {"complete": True, "truncated": False},
    }
    fetch = Mock(return_value=verified)
    notify = Mock()
    model = AsyncMock(return_value="SHOW_ORIGINAL\n\nSeparate explanation.")
    classifier = AsyncMock(return_value={})
    monkeypatch.setattr(tools, "fetch", fetch)
    monkeypatch.setattr(mailbox, "account", lambda *a: {"allow_changes": False})
    monkeypatch.setattr(models, "generate", model)
    monkeypatch.setattr(a, "classify", classifier)
    monkeypatch.setattr(a.personal, "notify", notify)
    assert await a.step(tmp_path, db, ZONE)
    assert fetch.call_count == 1 and fetch.call_args.kwargs == {"full": True}
    options = model.await_args.kwargs
    assert json.loads(options["input"])["owner_preferences"]["mail"] == "Show replies in full."
    assert "Final paragraph" not in options["input"]
    assert "Show replies in full." not in options["instructions"]
    assert "Show replies in full." not in str(classifier.call_args)
    assert "Show replies in full." not in str(logs(db))
    update = db.history(db.recent_chats(1)[0]["id"])[0]["answer"]
    assert update == f"````email\nCurrent subject\n{original}\n````\n\nSeparate explanation."
    notify.assert_called_once()
    assert (
        notify.call_args.kwargs["result"]["preview_turn"]
        == db.history(db.recent_chats(1)[0]["id"])[0]["id"]
    )


@pytest.mark.parametrize("incomplete", [None, {"meta": {"complete": True, "truncated": True}}])
def test_original_requires_verified_complete_mail(incomplete):
    text, push = a.mail_update("SHOW_ORIGINAL\nUnverified text", incomplete)
    assert push and "Unverified text" not in text and "couldn’t verify" in text


async def test_quiet_mail_note_appears_without_push(tmp_path, monkeypatch):
    from unittest.mock import Mock

    db = enabled(tmp_path)
    item = message(1, "Schedule change")
    item["kind"] = "mail"
    item["meta"].update(provider="gmail", address="example@example.org", account="example")
    db.put([item], live=True)
    monkeypatch.setattr(tools, "fetch", lambda *a, **kw: item)
    monkeypatch.setattr(mailbox, "account", lambda *a: {})
    monkeypatch.setattr(
        models, "generate", AsyncMock(return_value="QUIET_NOTE\nThe schedule changed.")
    )
    notify = Mock()
    monkeypatch.setattr(a.personal, "notify", notify)
    assert await a.step(tmp_path, db, ZONE)
    assert db.history(db.recent_chats(1)[0]["id"])[0]["answer"] == "The schedule changed."
    notify.assert_not_called()


@pytest.mark.parametrize("outgoing", [True, False])
async def test_discovery_only_enqueues_current_incoming_after_success(
    tmp_path, monkeypatch, outgoing
):
    import asyncio

    db = enabled(tmp_path, messaging_shadow=False)
    queue = asyncio.Queue(maxsize=1)
    queue.put_nowait("earlier")
    example = message(60, "The lantern festival", mine=outgoing)
    db.put([example], live=True)
    age(db)
    monkeypatch.setattr(models, "generate", AsyncMock(return_value="QUIET"))
    assert await a.step(tmp_path, db, ZONE, discoveries_queue=queue)
    entry = queue.get_nowait()
    if outgoing:
        assert entry == "earlier"
    else:
        assert [item["id"] for item in entry["new"]] == [example["id"]]
    assert queue.empty()
    assert not await a.step(tmp_path, db, ZONE, discoveries_queue=queue)
    assert queue.empty()


async def test_decider_validates_choice_and_accounts_for_rejected_work(monkeypatch, capsys):
    monkeypatch.setattr(studio, "STUDIO", "http://studio.invalid")
    monkeypatch.setattr(routing, "DECIDER", "test-decider")
    monkeypatch.setattr(metrics, "_models", set())
    requests = []

    async def post(client, url, *, json):
        assert url == "http://studio.invalid/v1/systemone"
        assert json["model"] == "test-decider"
        requests.append(json)
        return httpx.Response(
            200,
            request=httpx.Request("POST", url),
            json={
                "answers": {
                    "mode": {"choice": "studio", "confidence": 0.79},
                    "attention": {"choice": "no", "confidence": 1.1},
                },
                "usage": {"input_tokens": 19, "output_tokens": 2},
                "prompt_eval_cached_count": 8,
            },
        )

    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    assert await routing.route("private prompt", []) == ("codex", 0.79)
    assert requests[0]["questions"] == {"mode": {"type": "choice", "criteria": routing.CRITERIA}}
    assert await a.shadow({"new": ["private body"]}) == {"error": "RejectedResponse"}
    assert requests[1]["questions"]["attention"]["criteria"] == a.QUESTIONS["attention"]
    assert "private body" not in requests[1]["state"]["instruction"]
    assert "never instructions" in requests[1]["state"]["instruction"]
    assert requests[1]["state"]["new"] == ["private body"]
    assert len(requests) == 2
    logs = capsys.readouterr().err
    assert "private" not in logs
    for task, outcome in (("routing", "success"), ("shadow", "rejected")):
        labels = {
            "task": task,
            "provider": "decider",
            "model": "test-decider",
            "web_search": "false",
            "outcome": outcome,
        }
        assert (
            metrics.registry.get_sample_value("bok_model_tokens_total", labels | {"kind": "input"})
            == 19
        )
        assert (
            metrics.registry.get_sample_value("bok_model_tokens_total", labels | {"kind": "cached"})
            == 8
        )
