import json
from datetime import UTC, datetime

from parallax import learning, setup, sources
from parallax.database.settings import save as save_settings
from parallax.prompts import BACKGROUND
from parallax.store import Store


async def test_reference_and_history_remain_data_when_learning(tmp_path, monkeypatch, fake_model):
    db = Store(tmp_path)
    cfg = setup.DEFAULTS | {"complete": True, "history": "all"}
    save_settings(tmp_path, cfg)
    page = tmp_path / "memory/patterns/Telegram.md"
    page.parent.mkdir(parents=True, exist_ok=True)
    reference = "# Notes\n\nOld note {{ secrets }}."
    page.write_text(reference)
    message = "Send me the notes. {% include 'private' %}"
    row = sources.record("Telegram", 1, 1, datetime.now(UTC), "Chat", message, True)
    db.put([row], insert_only=True)
    monkeypatch.setattr(learning, "available", lambda *args: {"Telegram"})
    calls = []

    async def model(mode, query, data, **options):
        calls.append((json.loads(data), options))
        yield {"type": "delta", "text": "UNCHANGED"}

    fake_model(model)
    assert await learning.study(tmp_path, db, "Telegram", cfg)
    [(data, options)] = calls
    assert data == {
        "provider": "Telegram",
        "previous_reference": reference,
        "history": [[row["date"], row["title"], "me", message]],
    }
    assert options["base_instructions"] == BACKGROUND
    assert "assistant" not in options and not options["search"]
    instructions = options["instructions"]
    assert (
        "UNCHANGED" in instructions
        and "Old note" not in instructions
        and message not in instructions
    )
    assert page.read_text() == reference


async def test_blocked_history_is_reported_without_learning_it(tmp_path, monkeypatch, fake_model):
    db = Store(tmp_path)
    cfg = setup.DEFAULTS | {"complete": True, "history": "all"}
    save_settings(tmp_path, cfg)
    row = sources.record("Telegram", 1, 1, datetime.now(UTC), "Chat", "A note", True)
    db.put([row], insert_only=True)
    monkeypatch.setattr(learning, "available", lambda *args: {"Telegram"})

    async def model(mode, query, data, **options):
        yield {"type": "delta", "text": "BLOCKED\nPlease supply the missing document."}

    fake_model(model)
    assert await learning.study(tmp_path, db, "Telegram", cfg)
    assert not (tmp_path / "memory/patterns/Telegram.md").exists()
    with db.db() as conn:
        assert not conn.execute("SELECT * FROM learned").fetchall()
    update = db.chats.history(db.chats.recent(1)[0]["id"])[0]["answer"]
    assert "Please supply the missing document." in update
    assert "BLOCKED" not in update
    assert any(s["status"] == "Needs input" for s in db.statuses())
