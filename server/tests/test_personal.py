import io
import json
from email.message import EmailMessage
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from parallax import attention, personal, vision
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
        req = {**query, "shell": True}
        monkeypatch.delenv("PARALLAX_ALLOW_SHELL", raising=False)
        assert c.post("/v1/chat", json=req).status_code == 409
        monkeypatch.setattr(personal, "shell_enabled", lambda: True)
        for args in [
            {"mode": "studio"},
            {"attach": ["a"]},
            {"draft_for": "a"},
            {"temporary": True},
        ]:
            assert c.post("/v1/chat", json=req | args).status_code == 409
        assert c.post("/v1/chat", json=req).status_code == 200
        assert (
            calls[-1][1]["shell"]
            and not calls[-1][1]["search"]
            and "First note" not in calls[-1][0]
        )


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


@pytest.mark.parametrize("format,mime", [("PDF", "application/pdf"), ("PNG", "image/png")])
def test_studio_image_or_scanned_page(format, mime, monkeypatch):
    raw = io.BytesIO()
    Image.new("RGB", (60, 50)).save(raw, format)
    part = EmailMessage()
    part.set_content(raw.getvalue(), maintype=mime.split("/")[0], subtype=mime.split("/")[1])
    describe = Mock(return_value="visible text")
    monkeypatch.setattr(vision, "describe", describe)
    assert vision.extract(part) == ("visible text", True)
    assert describe.call_count == 1
