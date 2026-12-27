import stat

import pytest
from fastapi.testclient import TestClient

from parallax import pair


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(pair, "CREDENTIALS", tmp_path / "test.json")
    monkeypatch.setattr(pair, "pair", pair.Pair())
    with TestClient(pair.app, base_url=pair.ORIGIN) as c:
        yield c


def unlock(client):
    response = client.post(
        "/unlock", headers={"Origin": pair.ORIGIN}, data={"ticket": pair.pair.ticket}
    )
    assert response.status_code == 200


def test_unlock_is_single_use(client):
    assert client.get("/state").status_code == 403
    code = pair.pair.ticket
    unlock(client)
    assert (
        client.post("/unlock", headers={"Origin": pair.ORIGIN}, data={"ticket": code}).status_code
        == 403
    )
    pair.pair.expiry = 0
    assert client.get("/state").status_code == 403


def test_registration(client):
    unlock(client)
    page = client.get("/")
    assert page.headers["referrer-policy"] == "same-origin"
    assert page.headers["cache-control"] == "no-store"
    data = {"id": "12345678", "key": "ab" * 16}
    for origin in ("null", "https://example.org", pair.ORIGIN + "0"):
        assert client.post("/register", data=data, headers={"Origin": origin}).status_code == 403
    assert not pair.CREDENTIALS.exists()
    client.headers.update({"Origin": pair.ORIGIN})
    assert client.post("/register", data={}).status_code == 400
    assert client.post("/register", data=data).status_code == 200
    assert pair.read_app() == (int(data["id"]), data["key"])
    assert stat.S_IMODE(pair.CREDENTIALS.stat().st_mode) == 0o600
    assert client.get("/state").json()["registered"]
    assert client.post("/register", data=data).status_code == 409


def test_cookie_and_host(client):
    assert client.post("/register", headers={"Origin": pair.ORIGIN}).status_code == 403
    assert client.get("/", headers={"Host": "example.org"}).status_code == 403


def test_qr_lifecycle(client):
    unlock(client)
    pair.pair.show("telegram", "example-only")
    r = client.get("/code/telegram")
    assert r.content.startswith(b"\x89PNG") and r.headers["cache-control"] == "no-store"
    assert "example-only" not in client.get("/state").text
    pair.pair.status("telegram", "Connected")
    assert client.get("/code/telegram").status_code == 404


def test_whatsapp_is_independent_of_telegram_registration(client, monkeypatch):
    unlock(client)
    client.headers.update({"Origin": pair.ORIGIN})

    async def start_example(service):
        pair.pair.status(service, "Example started")

    monkeypatch.setattr(pair.pair, "begin", start_example)
    assert not client.get("/state").json()["registered"]
    assert client.post("/start/whatsapp").status_code == 200
    state = client.get("/state").json()["state"]
    assert state["whatsapp"] == "Example started"
    assert state["telegram"] == "Application required"


def test_pairing_needs_setup(client):
    unlock(client)
    client.headers.update({"Origin": pair.ORIGIN})
    assert client.post("/start/telegram").status_code == 409
    assert client.post("/start/other").status_code == 404
    assert client.post("/password", data={"password": "example"}).status_code == 409
    assert client.get("/register").status_code == 405
