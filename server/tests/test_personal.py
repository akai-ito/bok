import base64
import io
import json
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from parallax import agent, attention, personal, uploads
from parallax.api import make_app

KEY = "x" * 42


def test_personal_context_and_shell_boundary(tmp_path, monkeypatch):
    calls = []

    async def model(mode, q, p, **options):
        calls.append((p, options))
        yield {"type": "delta", "text": "Example"}

    app = make_app(tmp_path, KEY, runner=model)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as c:
        assert (
            c.put(
                "/v1/personal", json={"profile": "First note", "voice": "Second note"}
            ).status_code
            == 200
        )
        assert c.get("/v1/personal").json()["memory"]["voice"] == "Second note"
        query = {"question": "Please answer in plain text"}
        for temp in [False, True]:
            assert c.post("/v1/chat", json={**query, "temporary": temp}).status_code == 200
            assert ("First note" in calls[-1][0]) == (not temp)
            assert "Second note" not in calls[-1][0]
        from parallax import setup

        assert "assistant" not in calls[-1][1]
        for access in (False, True):
            setup.auth.save(
                tmp_path / "setup.json", setup.DEFAULTS | {"complete": True, "chat_full": access}
            )
            for mode in ("codex", "studio"):
                assert c.post("/v1/chat", json=query | {"mode": mode}).status_code == 200
                assert calls[-1][1]["assistant"].full is access
                assert "Second note" in calls[-1][0]
                assert c.post("/v1/chat", json=query | {"temporary": True}).status_code == 200
                assert "assistant" not in calls[-1][1]


def test_alert_payload_and_updates_thread(tmp_path, monkeypatch):
    app = make_app(tmp_path, KEY)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as c:
        req = {"token": "a" * 64, "sandbox": True}
        assert c.post("/v1/push", json=req).status_code == 409
        f = tmp_path / "apns.json"
        f.write_text(
            json.dumps(
                {"topic": "example", "team": "test", "key_id": "test", "private_key": "fake"}
            )
        )
        f.chmod(0o600)
        assert c.post("/v1/push", json=req).status_code == 200
        monkeypatch.setattr(personal.jwt, "encode", lambda *a, **k: "test")
        send = Mock(return_value=Mock(status_code=200))
        monkeypatch.setattr(personal.httpx.Client, "post", send)
        attention.post_update(app.state.store, "Private example")
        assert "Private example" not in str(send.call_args)
        assert "sandbox" in send.call_args.args[0] and send.call_args.kwargs["json"]["bok_updates"]
        first = c.get("/v1/updates").json()
        assert c.delete("/v1/push").status_code == 200
        attention.post_update(app.state.store, "Second")
        assert send.call_count == 1 and first["id"] == c.get("/v1/updates").json()["id"]


@pytest.mark.parametrize("format", ["PDF", "PNG"])
def test_uploaded_image_or_scanned_page(format):
    raw = io.BytesIO()
    Image.new("RGB", (60, 50)).save(raw, format)
    data = raw.getvalue()
    suffix = "." + format.lower()
    uploads.validate(suffix, data)
    info, image = agent.inspect_bytes("scan" + suffix, data)
    assert image and not info.get("text")
    with Image.open(io.BytesIO(base64.b64decode(image))) as preview:
        assert preview.format == "JPEG"
        preview.verify()
    if format == "PDF":
        assert info["pages"] == info["page"] == 1
        with pytest.raises(ValueError):
            agent.inspect_bytes("scan.pdf", data, page=2)
    else:
        assert info["size"] == (60, 50)


def test_completion_alert_counts_without_private_text(tmp_path, monkeypatch):
    db = make_app(tmp_path, KEY).state.store
    with db.db() as c:
        c.execute("""INSERT INTO preferences VALUES('personal.push',
            '{"token":"test","sandbox":false}')""")
    cfg = {"team": "test", "topic": "test", "private_key": "test", "key_id": "test"}
    monkeypatch.setattr(personal, "push_config", lambda home: cfg)
    monkeypatch.setattr(personal.jwt, "encode", lambda *args, **kw: "test")
    send = Mock(return_value=Mock(status_code=200))
    monkeypatch.setattr(personal.httpx.Client, "post", send)
    nodes = [
        {"component": "Column"},
        {"component": "Private title"},
        {"component": "Chart", "title": "Private chart"},
        {"component": "VegaChart", "spec": {"title": "Private chart"}},
        {"component": "Checklist", "title": "Private list"},
    ]
    result = {
        "status": "complete",
        "elapsed": 68.1,
        "steers": [{"text": "Private follow-up"}],
        "tools": [{"command": "Private command"}],
        "attachmentTitle": "Private attachment",
        "panel": {"createSurface": {"components": nodes}},
        "citations": [{"title": "Private page", "url": "https://example.org/private"}],
        "files": [{"name": "Private.pdf"}, {"name": "Private.jpg"}],
    }
    personal.notify(db, "thread", result=result)
    body = "Answered in 1m 8s · Chart · Checklist · 1 source · 2 files"
    assert send.call_args.kwargs["json"] == {
        "aps": {"alert": {"title": "Bok", "body": body}},
        "bok_thread": "thread",
    }
    attention.post_update(db, "Private update", files=[{"name": "Private.pdf"}])
    assert send.call_args.kwargs["json"] == {
        "aps": {"alert": {"title": "Bok", "body": "New assistant update · 1 file"}},
        "bok_updates": True,
    }
    assert "private" not in str(send.call_args_list).lower()


@pytest.mark.parametrize(
    "metadata,expected",
    [
        ({"elapsed": 0.2}, "Answered in under a second"),
        ({"elapsed": 59.85}, "Answered in 1m"),
        ({"elapsed": 5, "citations": [{}, {}]}, "Answered in 5s · 2 sources"),
        (
            {"elapsed": "Private", "files": "Private", "panel": {"title": "Private"}},
            "Your answer is ready",
        ),
    ],
)
def test_answer_notification_metadata(metadata, expected):
    assert personal.alert_body("thread", {"status": "complete", **metadata}) == expected
    assert personal.alert_body(None, {"status": "complete", **metadata}) == "New assistant update"


def test_notifications_use_just_finished_turn_and_exclude_temporary(tmp_path, monkeypatch):
    from threading import Event

    from parallax import routing, setup

    async def respond(mode, task, prompt, **kwargs):
        yield {"type": "delta", "text": "Private answer"}

    setup.auth.save(tmp_path / "setup.json", setup.DEFAULTS | {"complete": True})
    monkeypatch.setattr(routing, "run", respond)
    monkeypatch.setattr(routing, "STUDIO", "")
    called = Event()
    alerts = []

    def notify(db, thread, *, result):
        alerts.append((thread, result, db.history(thread)[-1]["result"]))
        called.set()

    monkeypatch.setattr(personal, "notify", notify)
    app = make_app(tmp_path, KEY, runner=respond)
    with TestClient(app, headers={"Authorization": "Bearer " + KEY}) as client:
        for temporary in (True, False):
            data = {"question": "Private question", "temporary": temporary}
            response = client.post("/v1/chat", json=data)
            assert response.status_code == 200
        assert called.wait(2)
        start = json.loads(response.text.splitlines()[0])
    [(thread, result, saved)] = alerts
    assert thread == start["thread"]
    assert result["status"] == saved["status"] == "complete"
    assert result["elapsed"] == saved["elapsed"]
