"""Isolated media storage and retrieval. No live providers or client sessions."""

import asyncio
from datetime import UTC, datetime
from io import BytesIO

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from parallax import api, chat_images, setup_workers, sources


@pytest.fixture()
def library(tmp_path):
    app = api.make_app(tmp_path, "k" * 40)
    with TestClient(app, headers={"Authorization": "Bearer " + "k" * 40}) as client:
        yield client, app.state.store


def message(service="WhatsApp", channel="room", title="Club", **kwargs):
    row = sources.record(service, channel, 1, datetime.now(UTC), title, "[image.png]", False)
    row["meta"].update(kwargs)
    return row


def png():
    buf = BytesIO()
    Image.new("RGB", (1800, 900)).save(buf, format="PNG")
    return buf.getvalue()


def test_only_downloaded_verified_messages_have_previews(library, tmp_path):
    client, db = library
    data = png()
    row = message()
    path = "/v1/messages/" + row["id"] + "/image"
    row["meta"]["media"] = sources.media("image.png", "image/png", len(data))
    db.put([row])
    assert client.get(path).status_code == 404

    async def fetch():
        return data

    asyncio.run(sources.download(tmp_path, row, fetch))
    db.put([row])
    preview = client.get(path)
    assert preview.headers["Content-Type"] == "image/jpeg"
    assert Image.open(BytesIO(preview.content)).size == (1200, 600)
    assert client.get(path, headers={"Authorization": ""}).status_code == 401
    row["meta"]["media"]["sha256"] = "different"
    db.put([row])
    assert client.get(path).status_code == 404
    assert chat_images.preview(b"invalid", 100) is None


def test_matching_chat_keeps_distinct_names_and_group_identity(library):
    client, db = library
    number = "+12025550107"
    direct = {"group": False, "conversation_phone": number}
    db.put(
        [
            message("Telegram", 1, "Alex", conversation_username="sample", **direct),
            message("WhatsApp", "dm", "Alexander", **direct),
            message(group=True, speaker="Alex", contact_name="Alex", sender_phone=number),
        ]
    )
    group, shared = client.get("/v1/conversations").json()
    assert group["phone"] is None and not group["aliases"]
    assert shared["phone"] == number
    assert {shared["title"], *shared["aliases"]} == {"Alex", "Alexander", "sample"}


def test_profile_cache_is_bounded_by_source_and_disconnect(library):
    client, db = library
    row = message("Telegram", 2, group=True)
    own = message("Telegram", 3, self_chat=True)
    db.put([row, own])
    key = row["meta"]["chat"]
    path = "/v1/conversations/other," + key + "/photo"
    assert client.get(path).status_code == 404
    calls = []

    async def fetch(peer):
        calls.append(peer)
        return png()

    for _ in range(2):
        asyncio.run(chat_images.collect(db, "Telegram", {key: 2, own["meta"]["chat"]: 3}, fetch))
    assert calls == [2]
    assert Image.open(BytesIO(client.get(path).content)).size == (144, 72)
    setup_workers.forget_cache(db, "telegram", {})
    assert client.get(path).status_code == 404


async def test_whatsapp_profile_reads_only_trusted_picture_host(monkeypatch):
    from types import SimpleNamespace

    import httpx

    from parallax import whatsapp_history

    requested = []

    def handler(request):
        requested.append(request.url.host)
        return httpx.Response(200, content=png())

    fake_web = httpx.AsyncClient(transport=httpx.MockTransport(handler))
    monkeypatch.setattr(whatsapp_history.httpx, "AsyncClient", lambda **kwargs: fake_web)
    pictures = iter(["https://invalid.test/sample", "https://example.whatsapp.net/photo"])

    def get_profile_picture(jid, extra):
        assert extra.Preview
        return SimpleNamespace(URL=next(pictures))

    client = SimpleNamespace(get_profile_picture=get_profile_picture)
    watcher = SimpleNamespace(client=client, history=SimpleNamespace(db=None))

    async def refresh(db, source, peers, fetch):
        assert source == "WhatsApp"
        assert await fetch("room@g.us") is None
        assert await fetch("room@g.us") == png()

    monkeypatch.setattr(chat_images, "refresh", refresh)
    await whatsapp_history.WatchClient.photos(watcher)
    assert requested == ["example.whatsapp.net"]
