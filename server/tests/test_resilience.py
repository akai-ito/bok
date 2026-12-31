"""Exercise the ASGI app and SQLite store with synthetic inputs and no network."""

import asyncio
import json
import threading
from collections import Counter
from datetime import UTC, datetime
from uuid import uuid4

import httpx
import pytest
from neonize.proto import Neonize_pb2 as wa

from parallax import sources
from parallax.api import make_app
from parallax.models import Task, metrics
from parallax.store import Store


def chat_outcomes():
    counts = Counter()
    for family in metrics.registry.collect():
        for sample in family.samples:
            if sample.name == "bok_model_requests_total" and sample.labels["task"] == Task.CHAT:
                counts[sample.labels["outcome"]] += sample.value
    return counts


def letter(key):
    return {
        "id": key,
        "kind": "mail",
        "source": "Mail",
        "date": "2030-01-02",
        "title": f"Workshop {key}",
        "body": "Is there space?",
        "meta": {"complete": True},
    }


@pytest.fixture()
async def phone(tmp_path, fake_model, onboarded):
    prompts = []
    paused = asyncio.Event()

    async def runner(mode, query, prompt, **options):
        prompts.append(prompt)
        if query.endswith("Wait"):
            yield {"type": "delta", "text": "Partial"}
            paused.set()
            await asyncio.Event().wait()
        if query.endswith("Fail"):
            yield {"type": "delta", "text": "Partial"}
            raise RuntimeError("internal diagnostic")
        yield {"type": "delta", "text": "Ready"}

    key = "example" * 6
    fake_model(runner)
    app = make_app(tmp_path, key)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={"Authorization": "Bearer " + key},
    ) as client:
        yield client, app.state.store, prompts, paused


async def test_cancel_releases_thread_without_polluting_next_prompt(phone):
    client, db, prompts, paused = phone
    before = chat_outcomes()
    thread, turn = str(uuid4()), str(uuid4())
    request = {"thread": thread, "turn": turn, "question": "Wait"}
    followup = {"thread": thread, "question": "Continue"}
    pending = asyncio.create_task(client.post("/v1/chat", json=request))
    try:
        await asyncio.wait_for(paused.wait(), timeout=3)
        assert db.chats.existing(turn)["result"]["status"] == "pending"
        assert (await client.post("/v1/chat", json=followup)).status_code == 409
    finally:
        pending.cancel()
        with pytest.raises(asyncio.CancelledError):
            await pending
    # A lost subscriber isn't a request to stop the search.
    assert db.chats.existing(turn)["result"]["status"] == "pending"
    assert (await client.delete(f"/v1/turns/{turn}/generation")).status_code == 204
    assert db.chats.existing(turn)["result"]["status"] == "interrupted"
    assert chat_outcomes() - before == {"cancelled": 1}
    response = await client.post("/v1/chat", json=followup)
    assert response.status_code == 200
    assert json.loads(response.text.splitlines()[-1])["type"] == "done"
    assert json.loads(prompts[-1].splitlines()[-1])["prior"] == []


async def test_retry_of_a_typed_turn_saved_before_dictation_retirement(phone):
    client, db, prompts, _ = phone
    turn = str(uuid4())
    db.chats.begin(turn, str(uuid4()), "Plan a walk")
    db.chats.finish(
        turn,
        "Head west",
        {
            "status": "complete",
            "binding": "8b2fb72e0537b7f1663b08db8335691964af66d27fa80da89b3fc78d0e2158b4",
        },
    )
    reply = await client.post("/v1/chat", json={"turn": turn, "question": "Plan a walk"})
    assert reply.status_code == 200
    assert json.loads(reply.text.splitlines()[1])["text"] == "Head west"
    assert not prompts


async def test_retry_finishes_while_first_request_loads_an_attachment(phone, monkeypatch):
    client, db, prompts, _ = phone
    db.put([letter("one")])
    turn = str(uuid4())
    request = {"turn": turn, "question": "Summarise", "attach": ["one"]}
    loading, release = threading.Event(), threading.Event()
    get = db.get

    def slow_read(key):
        if not loading.is_set():
            loading.set()
            assert release.wait(timeout=5)
        return get(key)

    monkeypatch.setattr(db, "get", slow_read)
    first = asyncio.create_task(client.post("/v1/chat", json=request))
    try:
        assert await asyncio.to_thread(loading.wait, 3)
        retry = await client.post("/v1/chat", json=request)
        assert retry.status_code == 200
    finally:
        release.set()
    assert (await first).status_code == 409
    assert len(prompts) == 1
    assert db.chats.existing(turn)["answer"] == "Ready"
    assert (await client.post("/v1/chat", json=request)).status_code == 200
    assert len(prompts) == 1


async def test_stop_keeps_only_revised_text_and_acknowledged_followups(
    tmp_path, fake_model, onboarded
):
    ready, resume, revised = asyncio.Event(), asyncio.Event(), asyncio.Event()

    async def run(*args, steering, **options):
        async def confirm(packet):
            steering.receive({"id": packet["id"], "result": {"turnId": "test"}})

        steering.start((confirm, "thread", "test"))
        yield {"type": "delta", "text": "Discarded"}
        ready.set()
        await resume.wait()
        yield {"type": "revision"}
        yield {"type": "delta", "text": "New fragment"}
        revised.set()
        await asyncio.Event().wait()

    key = "test" * 10
    fake_model(run)
    app = make_app(tmp_path, key)
    thread, turn = str(uuid4()), str(uuid4())
    path = f"/v1/turns/{turn}"
    follow = {"id": str(uuid4()), "text": "Only the morning"}
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={"Authorization": "Bearer " + key},
    ) as client:
        data = {"thread": thread, "turn": turn, "question": "Plan the day"}
        pending = asyncio.create_task(client.post("/v1/chat", json=data))
        try:
            await asyncio.wait_for(ready.wait(), 3)
            assert (await client.delete(f"/v1/threads/{thread}")).status_code == 409
            assert (await client.post(path + "/steer", json=follow)).json() == {"steers": [follow]}
            resume.set()
            await asyncio.wait_for(revised.wait(), 3)
        finally:
            assert (await client.delete(path + "/generation")).status_code == 204
            await pending
        assert (await client.get(path + "/stream")).status_code == 409
        (saved,) = (await client.get(f"/v1/threads/{thread}")).json()
        assert saved["answer"] == "New fragment"
        assert saved["result"] == {"status": "interrupted", "steers": [follow]}
        assert (await client.delete(f"/v1/threads/{thread}")).status_code == 200


async def test_disconnect_then_resume_same_generation(tmp_path, fake_model, onboarded):
    progress, release = asyncio.Event(), asyncio.Event()
    calls = []

    async def run(mode, query, prompt, **options):
        calls.append(query)
        yield {"type": "tool", "label": "Web search", "ref": "s", "state": "finished"}
        yield {"type": "delta", "text": "First "}
        progress.set()
        await release.wait()
        yield {"type": "delta", "text": "second [source](https://example.org)"}

    key = "test" * 10
    fake_model(run)
    app = make_app(tmp_path, key)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={"Authorization": "Bearer " + key},
    ) as client:
        turn = str(uuid4())
        path = f"/v1/turns/{turn}/stream"
        pending = asyncio.create_task(
            client.post("/v1/chat", json={"turn": turn, "question": "Search"})
        )
        await asyncio.wait_for(progress.wait(), timeout=3)
        pending.cancel()
        with pytest.raises(asyncio.CancelledError):
            await pending
        assert (await client.get(path + "?after=500")).status_code == 409
        resumed = asyncio.create_task(client.get(path + "?after=3"))
        await asyncio.sleep(0.02)
        release.set()
        lines = [json.loads(line) for line in (await resumed).text.splitlines()]
        assert [x["type"] for x in lines] == ["delta", "done"]
        assert lines[0]["text"].lstrip().startswith("second")
        result = (await client.get(path)).json()
        assert result["type"] == "snapshot" and result["text"].startswith("First second")
        assert result["tools"][0]["ref"] == "s" and len(result["citations"]) == 1
        assert "binding" not in result
        assert calls == ["Search"]
        assert (await client.get(f"/v1/turns/{uuid4()}/stream")).status_code == 404


@pytest.mark.parametrize("temporary", [True, False])
async def test_finishes_with_no_connected_client(tmp_path, temporary, fake_model, onboarded):
    before = chat_outcomes()
    started = asyncio.Event()
    release = asyncio.Event()
    finished = asyncio.Event()

    async def run(mode, query, prompt, **options):
        yield {"type": "delta", "text": "In progress."}
        started.set()
        await release.wait()
        yield {"type": "delta", "text": " Finished."}
        finished.set()

    key = "test" * 10
    fake_model(run)
    app = make_app(tmp_path, key)
    turn = str(uuid4())
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={"Authorization": "Bearer " + key},
    ) as client:
        request = {"question": "Plan", "turn": turn, "temporary": temporary}
        subscription = asyncio.create_task(client.post("/v1/chat", json=request))
        await asyncio.wait_for(started.wait(), timeout=3)
        subscription.cancel()
        with pytest.raises(asyncio.CancelledError):
            await subscription
        assert (await client.post("/v1/chat", json=request)).status_code == 409
    release.set()
    await asyncio.wait_for(finished.wait(), timeout=3)
    db = app.state.store
    if temporary:
        assert db.chats.existing(turn) is None
    else:
        row = db.chats.existing(turn)
        assert row["result"]["status"] == "complete" and row["answer"] == "In progress. Finished."
    assert chat_outcomes() - before == {"success": 1}


async def test_temporary_turn_has_no_reconnect_record(phone):
    client, db, _, _ = phone
    turn = str(uuid4())
    result = await client.post(
        "/v1/chat", json={"turn": turn, "question": "Hello", "temporary": True}
    )
    assert result.status_code == 200
    assert db.chats.existing(turn) is None
    assert (await client.get(f"/v1/turns/{turn}/stream")).status_code == 404


async def test_partial_draft_fails_without_saving_or_leaking_error(phone):
    client, db, _, _ = phone
    db.put([letter("one")])
    turn = str(uuid4())
    request = {"turn": turn, "question": "Fail", "draft_for": "one"}
    response = await client.post("/v1/chat", json=request)
    assert [json.loads(line)["type"] for line in response.text.splitlines()] == [
        "start",
        "delta",
        "error",
    ]
    assert "internal diagnostic" not in response.text
    assert db.chats.existing(turn)["result"]["status"] == "interrupted"
    assert db.chats.existing(turn)["answer"] == ""
    assert (await client.get("/v1/search?kind=draft")).json() == []
    assert (await client.post("/v1/chat", json=request)).status_code == 409


async def test_retry_with_different_reply_target_cannot_replay_first_draft(phone):
    client, db, prompts, _ = phone
    db.put([letter("one"), letter("two")])
    request = {"turn": str(uuid4()), "question": "Reply", "draft_for": "one"}
    first = await client.post("/v1/chat", json=request)
    draft = json.loads(first.text.splitlines()[-1])["draft"]
    assert db.get(draft)["meta"]["origin"] == "one"
    replay = await client.post("/v1/chat", json=request)
    assert json.loads(replay.text.splitlines()[-1])["draft"] == draft
    assert len(db.search("", "draft", 5, 0)) == 1
    retry = await client.post("/v1/chat", json={**request, "draft_for": "two"})
    assert retry.status_code == 409
    assert len(prompts) == 1


async def test_edit_with_message_provenance_cannot_be_attached_to_chat(phone):
    client, db, prompts, _ = phone
    message = sources.record("Telegram", 1, 2, datetime.now(UTC), "Test", "Example", False)
    db.put([message])
    note = {"title": "Test", "body": "First draft"}
    draft = (await client.post("/v1/notes/draft", json=note)).json()
    edit = {**note, "origin": message["id"], "source": "Telegram", "body": message["body"]}
    response = await client.put("/v1/drafts/" + draft["id"], json=edit)
    if response.status_code in (403, 409, 422):
        assert db.get(draft["id"])["body"] == note["body"]
        return
    assert response.status_code == 200
    request = {"question": "Rewrite", "attach": [draft["id"]], "temporary": True}
    assert (await client.post("/v1/chat", json=request)).status_code == 403
    assert not prompts


def test_failed_calendar_refresh_preserves_previous_snapshot(tmp_path, monkeypatch):
    db = Store(tmp_path)
    old = {**letter("old"), "kind": "event", "source": "Calendar"}
    db.put([old])
    db.status("Calendar", 1, "Read only")
    last_good = db.statuses()[0]["last"]
    (tmp_path / "icloud.json").write_text("{}")

    def timeout(_):
        raise TimeoutError("internal diagnostic")

    monkeypatch.setattr(sources.logging, "disable", lambda _: None)
    monkeypatch.setattr(sources, "agenda", timeout)

    def stop_at_retry(delay):
        assert delay == 1
        raise KeyboardInterrupt

    monkeypatch.setattr(sources, "sleep", stop_at_retry)
    with pytest.raises(KeyboardInterrupt):
        sources.watch(tmp_path, "calendar")
    assert db.get("old") == old
    status = next(s for s in db.statuses() if s["source"] == "Calendar")
    assert status["count"] == 1 and "TimeoutError" in status["status"]
    assert "reconnecting" in status["status"] and "internal diagnostic" not in status["status"]
    assert status["last"] == last_good
    assert all(s["source"] != "Mail" for s in db.statuses())


async def test_late_history_cannot_replace_newer_live_message(tmp_path, monkeypatch):
    from neonize.aioze import client
    from neonize.aioze.events import ConnectedEv, HistorySyncEv, MessageEv

    live = wa.Message()
    live.Info.MessageSource.Chat.User = "sample"
    live.Info.MessageSource.Chat.Server = "example.org"
    live.Info.ID = "same"
    live.Info.Timestamp = 1800000060000
    live.Message.conversation = "Updated"
    history = wa.HistorySync()
    chat = history.Data.conversations.add()
    chat.ID = "sample@example.org"
    for key, text in [("same", "Stale"), ("older", "Earlier")]:
        message = chat.messages.add().message
        message.key.ID = key
        message.messageTimestamp = 1800000000
        message.message.conversation = text

    callbacks = {}

    class SyntheticClient:
        def __init__(self, path):
            self.event = lambda kind: lambda fn: callbacks.setdefault(kind, fn)
            self.event.qr = lambda fn: fn

        async def mark_read(self, *args, **kwargs):
            pytest.fail("Receiving a WhatsApp message must leave it unread")

        async def connect(self):
            for kind, event in [(ConnectedEv, None), (MessageEv, live), (HistorySyncEv, history)]:
                await callbacks[kind](self, event)
            return asyncio.create_task(asyncio.Event().wait())

        async def disconnect(self):
            pass

    monkeypatch.setattr(client, "NewAClient", SyntheticClient)
    db = Store(tmp_path)
    await sources.read_whatsapp(tmp_path, db, seconds=0)
    rows = db.search("", "message", 10, 0)
    assert [r["body"] for r in rows] == ["Updated", "Earlier"]


@pytest.mark.parametrize("destination", ["queued", "deleted"])
async def test_late_update_cannot_recreate_draft(phone, monkeypatch, destination):
    client, db, _, _ = phone
    draft = (await client.post("/v1/notes/draft", json={"title": "A", "body": "Original"})).json()
    key = draft["id"]
    get = db.get

    def finish_while_editing(k):
        original = get(k)
        if k == key:
            with db.db() as conn:
                if destination == "deleted":
                    conn.execute("DELETE FROM drafts WHERE id=?", (k,))
                else:
                    conn.execute("UPDATE drafts SET kind='queued' WHERE id=?", (k,))
        return original

    monkeypatch.setattr(db, "get", finish_while_editing)
    response = await client.put("/v1/drafts/" + key, json={"title": "A", "body": "Edited"})
    assert response.status_code == 404
    item = get(key)
    if destination == "queued":
        assert item["kind"] == "queued" and item["body"] == "Original"
    else:
        assert item is None


async def test_error_recording_interruption_releases_chat(phone, monkeypatch):
    client, db, _, _ = phone
    thread = str(uuid4())

    def unavailable(turn):
        raise OSError("write failed")

    with monkeypatch.context() as patch:
        patch.setattr(db.chats, "interrupt", unavailable)
        with pytest.raises(OSError, match="write failed"):
            await client.post("/v1/chat", json={"thread": thread, "question": "Hello"})
    res = await client.post("/v1/chat", json={"thread": thread, "question": "Another question"})
    assert res.status_code == 200 and json.loads(res.text.splitlines()[-1])["type"] == "done"


def test_calendar_log_redacts_provider_details_and_stops_on_auth(tmp_path, monkeypatch, capsys):
    def unauthorized(*_):
        response = httpx.Response(401, request=httpx.Request("GET", "https://example.org/private"))
        response.raise_for_status()

    monkeypatch.setattr(sources, "refresh_calendar", unauthorized)
    monkeypatch.setattr(sources.logging, "disable", lambda _: None)
    with pytest.raises(SystemExit) as stopped:
        sources.watch(tmp_path, "calendar")
    assert stopped.value.code == 78
    report, reason = capsys.readouterr().err.splitlines()
    assert reason == "Sync stopped · HTTP 401"
    assert "private" not in report
    assert json.loads(report)["source"] == "calendar"
    assert Store(tmp_path).statuses()[0]["status"] == "Stopped · HTTP 401"


@pytest.mark.parametrize("source", ["gmail-sent", "calendar"])
def test_worker_crash_is_retryable_and_redacted(tmp_path, monkeypatch, source):
    def crash(*_):
        raise RuntimeError("private details")

    monkeypatch.setattr(sources.mailbox, "watch_folder", crash)
    monkeypatch.setattr(sources, "refresh_calendar", crash)
    monkeypatch.setattr(sources.logging, "disable", lambda _: None)
    with pytest.raises(SystemExit) as stopped:
        sources.watch(tmp_path, source)
    assert stopped.value.code == "Sync stopped · RuntimeError"


async def test_metrics_show_stops_and_work_without_source_data(phone):
    client, db, _, paused = phone
    db.stopped("Private name", "private reason")
    with db.db() as conn:
        conn.execute(
            "INSERT INTO attention(id,record,created,status) VALUES('a','b','c','pending')"
        )
    request = asyncio.create_task(client.post("/v1/chat", json={"question": "Private Wait"}))
    try:
        await asyncio.wait_for(paused.wait(), timeout=3)
        report = (await client.get("/metrics")).text
        assert "parallax_active_chats 1.0" in report
        assert 'parallax_attention{state="pending"} 1.0' in report
        assert "parallax_stopped_sources 1.0" in report
        assert "private" not in report.lower()
    finally:
        turn = db.chats.history(db.chats.recent(1)[0]["id"])[-1]
        await client.delete("/v1/turns/" + turn["id"] + "/generation")
        await request
    db.status("Private name", 1, "Synced")
    report = (await client.get("/metrics")).text
    assert "parallax_active_chats 0.0" in report
    assert "parallax_stopped_sources 0.0" in report
