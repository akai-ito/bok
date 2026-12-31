import json

from parallax import chat
from parallax.models import codex
from parallax.prompts import TASK
from parallax.store import Store


async def test_subject_after_vague_question_and_preserve_user_rename(tmp_path, fake_model):
    db = Store(tmp_path)
    db.chats.begin("a", "c", "What is this?")
    provisional = db.chats.finish("a", "A small museum of history.", {"status": "complete"})

    async def respond(mode, query, prompt, *, effort, **kwargs):
        assert mode == "studio" and effort == "off"
        assert kwargs["base_instructions"] == TASK
        assert "sidebar title" in kwargs["instructions"]
        assert "small museum" not in kwargs["instructions"]
        assert json.loads(prompt) == {"question": "What is this?", "answer": "A small museum"}
        assert kwargs["schema"] == chat.ChatTitle.model_json_schema()
        yield {"type": "delta", "text": json.dumps({"title": "Museum of History"})}

    fake_model(respond)
    for expected in ["Museum of History", "Mine"]:
        await chat.name_chat(db, "c", provisional, "What is this?", "A small museum")
        with db.db() as conn:
            assert conn.execute("SELECT title FROM chats WHERE id='c'").fetchone()[0] == expected
            conn.execute("UPDATE chats SET title='Mine' WHERE id='c'")


async def test_unstructured_title_cannot_leak_progress_into_sidebar(tmp_path, fake_model):
    db = Store(tmp_path)
    db.chats.begin("a", "c", "What is this?")
    provisional = db.chats.finish("a", "A museum.", {"status": "complete"})

    async def respond(*args, **kwargs):
        yield {"type": "delta", "text": "Checking files.Museum of History"}

    fake_model(respond)
    await chat.name_chat(db, "c", provisional, "What is this?", "A museum.")
    with db.db() as conn:
        assert conn.execute("SELECT title FROM chats WHERE id='c'").fetchone()[0] == provisional


def test_public_progress_only():
    out = codex.VisibleMessages()
    packet = {"item": {"id": "1", "type": "agentMessage", "phase": "commentary"}}
    out.read("item/started", packet)
    assert out.read("item/agentMessage/delta", {"itemId": "1", "delta": "Checking dates"}) is None
    assert out.read("item/reasoning/textDelta", {"itemId": "1", "delta": "hidden"}) is None
    part = out.read("item/agentMessage/delta", {"itemId": "1", "delta": " and opening times"})
    assert part == {
        "type": "tool",
        "label": "Progress",
        "ref": "1",
        "state": "started",
        "detail": "Checking dates and opening times",
    }
    assert out.read("item/completed", packet)["detail"] == part["detail"]


def test_notebook_links_resolve_only_existing_pages(tmp_path):
    from pathlib import Path

    from parallax import memory

    root = tmp_path / "memory"
    root.mkdir()
    (root / "one.md").write_text(
        "# Index\n\n[Trip](memory:trips/testing) [Gone](memory:gone) [Private](memory:../private)"
    )
    (root / "trips").mkdir()
    (root / "trips/testing.md").write_text("# A trip")
    (tmp_path / "private.md").write_text("outside")
    result = memory.read(tmp_path, memory.key(Path("one.md")))
    assert result["links"] == {"trips/testing": memory.key(Path("trips/testing.md"))}
    assert "memory:trips/testing" in result["body"]


def test_alerts_route_to_the_correct_destination_without_excerpts(tmp_path, monkeypatch):
    from unittest.mock import MagicMock

    from parallax import personal

    db = Store(tmp_path)
    with db.db() as conn:
        conn.execute("""INSERT INTO push_devices VALUES('iphone',
            '{"token":"test","sandbox":true}')""")
    cfg = {"team": "test", "topic": "test", "private_key": "test", "key_id": "test"}
    monkeypatch.setattr(personal, "push_config", lambda home: cfg)
    monkeypatch.setattr(personal.jwt, "encode", lambda *args, **kw: "test")
    client = MagicMock()
    post = client.return_value.__enter__.return_value.post
    post.return_value.status_code = 200
    monkeypatch.setattr(personal.httpx, "Client", client)
    personal.notify(db, "thread")
    assert post.call_args.kwargs["json"] == {
        "aps": {"alert": {"title": "Bok", "body": "Your answer is ready"}},
        "bok_thread": "thread",
    }
    personal.notify(db)
    assert post.call_args.kwargs["json"]["bok_updates"] is True
    assert "bok_thread" not in post.call_args.kwargs["json"]
