import json

import pytest

from parallax.discoveries import candidate, research, respond, shelf
from parallax.models import Reason, RejectedResponse
from parallax.prompts import RESEARCH, render
from parallax.store import Store


def finding(i):
    return json.dumps(
        {
            "title": f"Paper illusion {i}",
            "body": "Imagine a paper wheel. Turn it slowly while looking through the small holes.",
            "hook": "Why are the stripes moving?",
            "publisher": "Example Workshop",
            "url": f"https://example.org/exhibits/{i}",
            "why": "An example of motion through a slit.",
        }
    )


def test_shelf_is_read_only_and_dismissal_persists(tmp_path):
    db = Store(tmp_path)
    rows = [candidate(finding(i), "Paper") for i in range(5)]
    db.put(rows)
    before = [db.get(row["id"]) for row in rows]
    page = shelf(db)
    assert len(page["items"]) == 5
    assert shelf(db) == page
    assert [db.get(row["id"]) for row in rows] == before
    dismissed = page["items"][0]["id"]
    respond(db, dismissed, "dismissed")
    assert shelf(Store(tmp_path))["items"] == page["items"][1:]


def test_save_keeps_source(tmp_path):
    db = Store(tmp_path)
    row = candidate(finding(6), "Paper")
    db.put([row])
    for _ in range(2):
        respond(db, row["id"], "saved")
    items = db.search("Paper", "saved", 10, 0)
    assert len(items) == 1 and items[0]["meta"]["link"] == row["meta"]["link"]
    assert shelf(db)["items"][0]["meta"]["state"] == "saved"


async def test_research_requires_tool_and_deduplicates(tmp_path, fake_model):
    db = Store(tmp_path)
    from parallax.models import Task, preferences

    preferences.save(db, Task.DISCOVERY, preferences.Overrides(model="research-model"))

    async def fake(mode, topic, payload, **options):
        assert (
            mode == "codex"
            and options["model"] == "research-model"
            and options["search"]
            and options["base_instructions"] == RESEARCH
        )
        instructions = options["instructions"]
        assert RESEARCH not in instructions and "phone screen" not in instructions
        assert (RESEARCH + instructions).count(render("shared/requirements.md")) == 1
        assert "Use web search" in instructions
        data = json.loads(payload)
        assert data["public_topic"] == topic
        assert set(data) == {"public_topic", "avoid_these_previous_finds"}
        assert "Paper illusion 7" not in instructions
        if topic == "repeat":
            assert data["avoid_these_previous_finds"] == [
                {"title": "Paper illusion 7", "url": "https://example.org/exhibits/7"}
            ]
        if topic != "no tool":
            yield {
                "type": "tool",
                "label": "Web search",
                "state": "finished",
                "failed": topic == "failed search",
            }
        yield {"type": "delta", "text": "{" if topic == "broken JSON" else finding(7)}

    fake_model(fake)
    for topic in ("no tool", "failed search"):
        with pytest.raises(RejectedResponse, match="did not complete a web search") as error:
            await research(db, topic)
        assert error.value.reason == Reason.INVALID_OUTPUT
    with pytest.raises(RejectedResponse, match="could not be verified") as error:
        await research(db, "broken JSON")
    assert error.value.reason == Reason.INVALID_JSON
    assert not shelf(db)["items"]
    assert await research(db, "paper")
    assert not await research(db, "repeat")


def test_reject_local_or_script():
    for bad in ("http://127.0.0.1/", "javascript:alert(1)", "https://127.0.0.1/"):
        with pytest.raises(ValueError):
            candidate(finding(9).replace("https://example.org/exhibits/9", bad), "Paper")


def test_progress_is_separate_from_final():
    from parallax.models.codex import VisibleMessages

    o = VisibleMessages()
    update = {"item": {"type": "agentMessage", "phase": "commentary", "id": "t1"}}
    assert o.read("item/started", update)["type"] == "tool"
    assert o.read("item/agentMessage/delta", {"itemId": "t1", "delta": "Checking..."}) is None
    assert o.read("item/completed", update)["state"] == "finished"
    assert o.read("item/agentMessage/delta", {"itemId": "t2", "delta": "Done"})["text"] == "Done"


def test_search_deduplicates_and_honours_dismissal(tmp_path):
    db = Store(tmp_path)
    row = candidate(finding(4), "Paper")
    db.put([row])
    respond(db, row["id"], "saved")
    rows = db.search("paper", "", 20, 0)
    assert len(rows) == 1 and rows[0]["kind"] == "saved"
    assert db.delete(rows[0]["id"])
    assert db.get(row["id"])["meta"]["state"] == "new"
    respond(db, row["id"], "dismissed")
    assert not db.search("paper", "", 20, 0)
    assert db.search("paper", "discovery", 20, 0, include_hidden=True)
