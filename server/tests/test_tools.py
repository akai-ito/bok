import json
from datetime import UTC, datetime, timedelta

import pytest

from parallax import sources, tools, tools_files
from parallax.mailbox import MailError
from parallax.store import Store


def test_catalog_has_small_schema_and_no_delivery_operation(tmp_path):
    catalog = {t["name"]: t["parameters"] for t in tools.catalog()}
    assert set(catalog) == {
        "search_sources",
        "open_item",
        "mailbox_info",
        "change_mail",
        "save_draft",
        "calendar_event",
        "contact_card",
    }
    assert catalog["calendar_event"]["properties"]["title"] == {"type": "string"}
    assert "$ref" not in json.dumps(catalog)
    for name, args in [
        ("send", {}),
        ("change_mail", {"id": "x", "flagged": "False"}),
        ("calendar_event", {"action": "create", "attendees": ["stranger"]}),
        ("save_draft", {"provider": "gmail", "body": "Hello", "send": True}),
    ]:
        with pytest.raises(MailError):
            tools.execute(tmp_path, Store(tmp_path), name, args)


def test_cross_source_search_and_quoted_message_isolation(tmp_path):
    db = Store(tmp_path)
    (tmp_path / "whatsapp.db").touch()
    (tmp_path / "telegram.session").touch()
    db.status("WhatsApp", 1, "Receiving")
    db.status("Telegram", 1, "Receiving")
    start = datetime(2031, 5, 6, 10, tzinfo=UTC)
    rows = [
        sources.record(
            "WhatsApp", "party", i, start + timedelta(minutes=i), "Plans", str(i), i % 2 == 1
        )
        for i in range(23)
    ]
    other = sources.record("WhatsApp", "different", 1, start, "Plans", "Unrelated", False)
    item = sources.record("Telegram", "party", 0, start, "Plans", "Tuesday", False)
    rows[-1]["meta"]["reply"] = rows[0]["id"]
    db.put([*rows, other, item])
    assert tools.search(tmp_path, db, "Tuesday")["items"][0]["source"] == "Telegram"
    assert not tools.search(tmp_path, db, "Tuesday", source="whatsapp")["items"]
    assert not tools.search(tmp_path, db, "Plans", start="2031-05-07")["items"]
    history = tools.open_item(tmp_path, db, rows[-1]["id"], thread=True)["items"]
    assert len(history) == 21 and history[0]["id"] == rows[0]["id"]
    assert not any(r["id"] in {item["id"], other["id"]} for r in history)
    rows[-1]["meta"]["reply"] = other["id"]
    db.put([rows[-1]])
    history = tools.open_item(tmp_path, db, rows[-1]["id"], thread=True)["items"]
    assert len(history) == 20 and history[-1]["id"] == rows[-1]["id"]
    assert tools.library_search(tmp_path, db, "Tuesday", "attach", 10, 0)[0]["id"] == item["id"]
    assert len(tools.library_search(tmp_path, db, "Plans", "", 10, 20)) == 5


def test_unavailable_provider_explicit_and_no_stale_search(tmp_path, monkeypatch):
    db = Store(tmp_path)
    row = {
        "id": "old",
        "kind": "mail",
        "source": "Gmail",
        "body": "Missing",
        "title": "Old",
        "date": "2030-01-01",
        "meta": {"provider": "gmail"},
    }
    local = sources.record("WhatsApp", 1, 2, datetime.now(UTC), "Plans", "Missing", False)
    db.put([row, local])
    (tmp_path / "whatsapp.db").touch()
    db.status("WhatsApp", 1, "Receiving")
    assert tools.search(tmp_path, db, "Missing", source="mail")["errors"]
    (tmp_path / "gmail.json").write_text("{}")

    def fail(*args):
        raise OSError("private diagnostic")

    monkeypatch.setattr(tools.tools_mail, "scan", fail)
    result = tools.search(tmp_path, db, "Missing")
    assert [r["id"] for r in result["items"]] == [local["id"]]
    assert result["errors"] and "private diagnostic" not in str(result)
    with pytest.raises(MailError, match="gmail"):
        tools.library_search(tmp_path, db, "Missing", "mail", 10, 0)


def test_no_workspace_traversal_links_or_oversize_files(tmp_path):
    info = tools_files.export(tmp_path, b"report", "../filename.txt", "text/plain")
    assert tools_files.load(tmp_path, info["path"], 6) == b"report"
    assert info["name"] == "filename.txt" and ".." not in info["path"]
    root = tmp_path / "workspace"
    secret = tmp_path / "example.txt"
    secret.write_text("test")
    (root / "symlink").symlink_to(secret)
    (root / "directory").symlink_to(tmp_path)
    (root / "hardlink").hardlink_to(secret)
    for file in (
        "../example.txt",
        str(secret),
        "symlink",
        "directory/example.txt",
        "hardlink",
        info["path"],
    ):
        with pytest.raises(MailError):
            tools_files.load(tmp_path, file, 5)


def test_removing_export_is_scoped_and_idempotent(tmp_path):
    target = tools_files.export(tmp_path, b"target", "file.txt", "text/plain")
    other = tools_files.export(tmp_path, b"other", "file.txt", "text/plain")
    for path in (target["path"], target["path"], "../example.txt"):
        tools_files.remove_export(tmp_path, path)
    assert tools_files.load(tmp_path, other["path"], 10) == b"other"
    assert not (tmp_path / "workspace" / target["path"]).exists()


@pytest.mark.parametrize(
    ("provider", "source", "session"),
    [("whatsapp", "WhatsApp", "whatsapp.db"), ("telegram", "Telegram", "telegram.session")],
)
def test_message_sync_distinguishes_disconnected_active_stale_and_failed(
    tmp_path, provider, source, session
):
    db = Store(tmp_path)
    row = sources.record(source, "one", 1, datetime.now(UTC), "Chat", "Example", False)
    db.put([row])

    def find():
        state = tools.search(tmp_path, db, "Example", source=provider)
        return state["sync"][provider], state["errors"], state["items"]

    sync, errors, items = find()
    assert not sync["connected"] and "disconnected" in errors[0] and not items
    (tmp_path / session).touch()
    db.status(source, 1, "Receiving")
    sync, errors, items = find()
    assert sync["connected"] and not sync["stale"] and not errors and items
    previous = (datetime.now(UTC) - timedelta(hours=1)).isoformat()
    with db.db() as c:
        c.execute("UPDATE sync SET last=? WHERE source=?", (previous, source))
    sync, errors, items = find()
    assert sync["stale"] and sync["last_sync"] == previous and errors and items
    db.stopped(source, "Unavailable")
    sync, errors, items = find()
    assert sync["stale"] and "Stopped" in errors[0] and items
