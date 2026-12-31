import base64
from http import HTTPStatus

import httpx
import pytest
from fastapi.testclient import TestClient

from parallax.api import make_app


@pytest.fixture
def owner(tmp_path, onboarded):
    key = "a" * 45
    with TestClient(make_app(tmp_path, key), headers={"Authorization": "Bearer " + key}) as c:
        yield c


def test_speech_private_and_explicit(tmp_path, owner, monkeypatch):
    line = {"text": "An example.", "voice": "sohee", "tone": "warm", "language": "English"}
    assert (
        owner.post("/v1/voice/speak", json=line, headers={"Authorization": ""}).status_code == 401
    )
    assert owner.post("/v1/voice/speak", json=line).status_code == 503
    token = "b" * 45
    (tmp_path / "voice.token").write_text(token)
    for key, bad in (("voice", "x"), ("tone", "unknown"), ("text", " "), ("text", "a" * 301)):
        result = owner.post("/v1/voice/speak", json={**line, key: bad})
        assert result.status_code == 422 and "An example" not in result.text
    assert owner.post("/v1/voice/speak", json={"text": "a" * 5000}).status_code == 413
    wav = base64.b64encode(b"RIFF" + bytes(180)).decode()

    async def post(self, url, *, headers, json):
        assert headers == {"Authorization": "Bearer " + token}
        assert url.endswith("/speak")
        assert json == line
        reply = {"wav": wav, "other": "do not forward"}
        return httpx.Response(200, json=reply, request=httpx.Request("POST", url))

    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    result = owner.post("/v1/voice/speak", json=line)
    assert result.json() == {"wav": wav} and result.headers["Cache-Control"] == "no-store"

    async def bad(self, *args, **kwargs):
        raise httpx.ConnectError("private detail")

    monkeypatch.setattr(httpx.AsyncClient, "post", bad)
    result = owner.post("/v1/voice/speak", json=line)
    assert result.status_code == 502 and "private" not in result.text


def test_retired_practice_and_dictation_routes_are_gone(owner):
    for path in (
        "practice",
        "practice/check",
        "practice/suggestions",
        "voice/listen",
        "voice/refine",
    ):
        assert owner.post(f"/v1/{path}", json={}).status_code == HTTPStatus.NOT_FOUND
    assert owner.get("/v1/practice/suggestions").status_code == HTTPStatus.NOT_FOUND


def test_voxtral_presets_and_model_boundaries(tmp_path, owner, monkeypatch):
    (tmp_path / "voice.token").write_text("b" * 45)
    forwarded = []
    wav = base64.b64encode(b"RIFF" + bytes(180)).decode()

    async def post(self, url, *, headers, json):
        forwarded.append(json)
        return httpx.Response(200, json={"wav": wav}, request=httpx.Request("POST", url))

    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    path = "/v1/voice/speak"
    line = {
        "text": "Hello",
        "voice": "casual_female",
        "language": "English",
        "match_language": True,
    }
    for fields in (
        {},
        {"voice": "casual_male"},
        {"voice": "neutral_female"},
        {"voice": "neutral_male"},
        {"voice": "cheerful_female"},
        {"language": "French", "match_language": False},
        {"language": "Spanish"},
        {"language": "Hindi"},
        {"language": "Arabic"},
    ):
        body = line | fields
        assert owner.post(path, json=body).json() == {"wav": wav}
        assert forwarded.pop() == body
    for fields in (
        {"voice": "sohee"},
        {"tone": "warm"},
        {"language": "Japanese"},
        {"voice": "unavailable"},
        {"match_language": "no"},
    ):
        assert owner.post(path, json=line | fields).status_code == 422
    assert forwarded == []
