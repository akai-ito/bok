from datetime import UTC, datetime, timedelta

import pytest
from fastapi.testclient import TestClient

from parallax import api, sources


@pytest.fixture()
def library(tmp_path):
    app = api.make_app(tmp_path, "k" * 40)
    with TestClient(app, headers={"Authorization": "Bearer " + "k" * 40}) as client:
        yield client, app.state.store


def message(source, chat, index, *, mine=False, **meta):
    when = datetime(2025, 1, 1, tzinfo=UTC) + timedelta(seconds=index)
    row = sources.record(
        source, chat, index, when, "Club" if meta.get("group") else "Alex", f"Update {index}", mine
    )
    row["meta"].update(meta)
    return row


def test_conversations_group_by_identity_and_open_originals(library):
    client, db = library
    number = "+12025550107"
    direct = {"group": False, "conversation_phone": number}
    a = message("Telegram", 1, 1, **direct)
    b = message("WhatsApp", "a", 2, **direct)
    group = message("WhatsApp", "club", 3, group=True, sender_phone=number, speaker="Kai")
    c = message("Telegram", 1, 4, mine=True, **direct)
    db.put([a, b, group, c])
    path = "/v1/conversations"
    shared, club = client.get(path).json()
    assert shared["sources"] == ["Telegram", "WhatsApp"] and shared["speaker"] == "You"
    assert club["group"] and club["speaker"] == "Kai"
    invalid = a["meta"]["chat"] + "," + group["meta"]["chat"]
    assert client.get(path + "/" + invalid).status_code == 404
    thread = path + "/" + shared["id"]
    first = client.get(thread, params={"limit": 2}).json()
    assert [item["id"] for item in first] == [c["id"], b["id"]]
    db.put([message("Telegram", 1, 5, mine=True, **direct)])
    earlier = client.get(thread, params={"before": b["id"]}).json()
    assert [item["id"] for item in earlier] == [a["id"]]
    assert client.get(thread, params={"before": group["id"]}).status_code == 404
    [only] = client.get(path, params={"source": "Telegram"}).json()
    assert only["sources"] == ["Telegram"]
    results = client.get(path + "/search", params={"source": "WhatsApp", "q": "club Kai"}).json()
    assert [item["id"] for item in results] == [group["id"]]
    assert client.get(path, params={"source": "unknown"}).status_code == 422


def test_never_merge_ambiguous_self_or_name_only_chats(library):
    client, db = library
    phone = "+12025550107"
    direct = {"group": False, "conversation_phone": phone}
    db.put(
        [
            message("Telegram", 1, 1, **direct),
            message("WhatsApp", "a", 2, **direct),
            message("Telegram", 2, 3, **direct),
            message("WhatsApp", "b", 4, group=False),
            message("Telegram", 3, 5, group=False),
            message("WhatsApp", "self", 6, group=False, self_chat=True),
        ]
    )
    assert len(client.get("/v1/conversations").json()) == 6
    assert (
        len(client.get("/v1/conversations/search", params={"q": "update", "offset": 4}).json()) == 2
    )
