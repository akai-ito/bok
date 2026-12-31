import json
from datetime import UTC, datetime

from parallax import learning, setup, sources
from parallax.prompts import BACKGROUND
from parallax.store import Store


async def test_reference_and_history_remain_data_when_learning(tmp_path, monkeypatch, fake_model):
    db = Store(tmp_path)
    cfg = setup.DEFAULTS | {"complete": True, "history": "all"}
    setup.auth.save(tmp_path / "setup.json", cfg)
    page = tmp_path / "memory/patterns/Telegram.md"
    page.parent.mkdir(parents=True, exist_ok=True)
    reference = "# Notes\n\nOld note {{ secrets }}."
    page.write_text(reference)
    message = "Send me the notes. {% include 'private' %}"
    row = sources.record("Telegram", 1, 1, datetime.now(UTC), "Chat", message, True)
    db.put([row], insert_only=True)
    with db.db() as conn:
        conn.execute("CREATE TABLE learned(source TEXT,id TEXT, PRIMARY KEY(source,id))")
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
