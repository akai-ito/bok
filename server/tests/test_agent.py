import json
import subprocess
from datetime import UTC, datetime
from unittest.mock import AsyncMock
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from parallax import agent, api, attention, backup, learning, memory, setup, sources, store


def ready(home, **choices):
    setup.auth.save(home / "setup.json", setup.DEFAULTS | {"complete": True} | choices)


def client(home, **options):
    return TestClient(
        api.make_app(home, "x" * 40, **options), headers={"Authorization": "Bearer " + "x" * 40}
    )


def test_page_import_revision_private_git_and_conflicts(tmp_path):
    archive = tmp_path / "import"
    archive.mkdir()
    (archive / "a.md").write_text("# Friends\n\nAlex likes tea.")
    (archive / "b.md").write_text("# Books\n\nNotes")
    (archive / "alias.md").symlink_to(archive / "a.md")
    with client(tmp_path) as c:
        pages = c.get("/v1/memory").json()
        assert len(pages) == 2 and all(p["selected"] for p in pages)
        key = pages[0]["id"]
        assert c.put("/v1/memory", json={"ids": [key]}).json() == {"count": 1}
        assert len(c.get("/v1/memory/pages").json()) == 1
        url = "/v1/memory/pages/" + key
        old = c.get(url).json()
        changed = old | {"body": "Alex likes coffee."}
        assert c.put(url, json=changed).json()["body"] == changed["body"]
        assert c.put(url, json=old).status_code == 409
        assert c.put("/v1/memory", json={"ids": [key]}).json() == {"count": 0}
        assert c.get(url).json()["body"] == changed["body"]
        assert c.get("/v1/memory").json()[0]["imported"]

    def git(*args):
        return subprocess.check_output(["git", "-C", tmp_path / "memory", *args], text=True).strip()

    assert git("rev-list", "--count", "HEAD") == "2"
    assert git("ls-files") == "a.md"
    assert not git("remote")


def test_backup_refuses_public_destination(monkeypatch, tmp_path):
    memory.edit(tmp_path, "Example", "Test")
    original = subprocess.run
    calls = []

    def fake(argv, **kwargs):
        calls.append(argv)
        if argv[0] == "gh":
            return subprocess.CompletedProcess(argv, 0, stdout="PUBLIC")
        return original(argv, **kwargs)

    monkeypatch.setattr(subprocess, "run", fake)
    with pytest.raises(PermissionError):
        backup.backup(tmp_path, "owner/example")
    assert not any("push" in call for call in calls)


def test_real_chat_tools_and_immutable_file_result(tmp_path):
    ready(tmp_path)

    async def model(mode, query, prompt, assistant, **kwargs):
        assert "Hello from a chat" in prompt
        file = assistant.workspace / "report.txt"
        file.write_text("Original")
        result, _, ok = assistant.call("publish_file", {"path": "report.txt"})
        assert ok and "report.txt" in result
        file.write_text("Changed")
        yield {"type": "delta", "text": "Report attached."}

    with client(tmp_path, runner=model) as c:
        row = sources.record(
            "Telegram", 1, 1, datetime.now(UTC), "Alex", "Hello from a chat", False
        )
        c.app.state.store.put([row])
        req = {
            "turn": str(uuid4()),
            "attach": [row["id"]],
            "question": "Please reply in plain text",
        }
        result = [json.loads(s) for s in c.post("/v1/chat", json=req).text.splitlines()]
        file = result[-1]["files"][0]
        assert c.get("/v1/threads/" + result[0]["thread"]).json()[-1]["result"]["files"] == [file]
        path = "/v1/files/" + file["id"]
        assert c.get(path).content == b"Original"
        assert c.get(path, headers={"Authorization": "invalid"}).status_code == 401
        assert c.get("/v1/files/" + str(uuid4())).status_code == 404
        assert json.loads(c.post("/v1/chat", json=req).text.splitlines()[-1])["files"] == [file]


def test_shell_access_scoped_and_revoked(tmp_path):
    db = store.Store(tmp_path)
    ready(tmp_path, chat_full=True, background=True)
    chat = agent.Assistant(tmp_path, db, "test")
    worker = agent.Assistant(tmp_path, db, "background", background=True)
    args = {"command": "printf example > report.txt"}
    assert not worker.call("shell", args)[2]
    assert chat.call("shell", args)[2]
    assert (chat.workspace / "report.txt").read_text() == "example"
    ready(tmp_path, background_full=True)
    assert not chat.call("shell", args)[2]
    assert not worker.call("shell", args)[2]
    assert not worker.call("publish_file", {"path": "../setup.json"})[2]


@pytest.mark.parametrize("fmt", ["PNG", "PDF"])
def test_open_real_image_and_scanned_pdf(tmp_path, fmt):
    db = store.Store(tmp_path)
    ready(tmp_path)
    chat = agent.Assistant(tmp_path, db, "test")
    Image.new("RGB", (180, 100)).save(chat.workspace / "sample", fmt)
    result, image, ok = chat.call("inspect_file", {"path": "sample"})
    assert ok and image and ("pages" in result or "size" in result)
    (chat.workspace / "bad").write_bytes(b"%PDF?")
    assert not chat.call("inspect_file", {"path": "bad"})[2]
    assert chat.call("inspect_file", {"path": "sample"})[2]


async def test_history_is_learning_only_and_resumes(tmp_path, monkeypatch):
    db = store.Store(tmp_path)
    ready(tmp_path)
    cfg = setup.load(tmp_path)
    rows = [
        sources.record("Telegram", 1, i, datetime.now(UTC), "Chat", body, True)
        for i, body in enumerate(["Hello", "Private term"])
    ]
    db.put(rows, insert_only=True)
    (tmp_path / "history-exclusions.txt").write_text("private term")
    with db.db() as c:
        c.execute("CREATE TABLE learned(source TEXT,id TEXT, PRIMARY KEY(source,id))")
    monkeypatch.setattr(learning, "available", lambda *a: {"Telegram"})
    model = AsyncMock(return_value="Prefers brief greetings.")
    monkeypatch.setattr(attention, "generate", model)
    for _ in range(2):
        await learning.study(tmp_path, db, "Telegram", cfg)
    assert model.await_count == 1
    assert model.call_args.args[1] == "studio"
    assert "Hello" in model.call_args.args[2] and "Private term" not in model.call_args.args[2]
    assert len(model.call_args.args) == 3
    assert not attention.claim(db)
    assert next(memory.listing(tmp_path / "memory"))["preview"].startswith("Prefers")


def test_fresh_setup_blocks_models_and_mail(tmp_path):
    setup.auth.save(tmp_path / "setup.json", {"complete": False})
    with client(tmp_path) as c:
        assert c.get("/v1/setup").json()["complete"] is False
        assert c.post("/v1/chat", json={"question": "Hello"}).status_code == 409
        assert c.get("/v1/mail/accounts").status_code == 409


def test_restoring_cancelled_event_makes_it_busy():
    from icalendar import Event

    from parallax import organize

    event = Event()
    event.add("SUMMARY", "Dinner")
    organize.change_event(event, "cancel", {})
    organize.change_event(event, "restore", {})
    assert "X-BOK-CANCELLED" not in event and str(event["SUMMARY"]) == "Dinner"
    assert str(event["TRANSP"]) == "OPAQUE"


def test_history_excludes_live_messages_even_when_actions_are_off(tmp_path):
    db = store.Store(tmp_path)
    with db.db() as c:
        c.execute(
            "INSERT INTO preferences VALUES('history.start.telegram','2026-01-01T00:00:00+00:00')"
        )
    db.put(
        [
            sources.record(
                "Telegram",
                "chat",
                year,
                datetime(year, 1, 2, tzinfo=UTC),
                "Example",
                "hello",
                False,
            )
            for year in (2025, 2026)
        ]
    )
    rows = list(learning.records(tmp_path, db, "Telegram", None))
    assert len(rows) == 1 and rows[0]["date"].startswith("2025")
