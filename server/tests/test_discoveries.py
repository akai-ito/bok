import json

import pytest

from parallax.discoveries import candidate, research, respond, shelf
from parallax.engine import ModelError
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


def test_one_feature_then_quiet(tmp_path):
    db = Store(tmp_path)
    db.put([candidate(finding(i), "Paper") for i in range(5)])
    page = shelf(db)
    assert page["featured"] and len(page["items"]) == 5
    assert shelf(db)["featured"] == page["featured"]
    respond(db, page["featured"], "dismissed")
    after = shelf(Store(tmp_path))
    assert not after["featured"] and len(after["items"]) == 4


def test_save_keeps_source(tmp_path):
    db = Store(tmp_path)
    row = candidate(finding(6), "Paper")
    db.put([row])
    for _ in range(2):
        respond(db, row["id"], "saved")
    items = db.search("Paper", "saved", 10, 0)
    assert len(items) == 1 and items[0]["meta"]["link"] == row["meta"]["link"]
    assert not shelf(db)["featured"]


async def test_research_requires_tool_and_deduplicates(tmp_path):
    db = Store(tmp_path)

    async def fake(mode, topic, prompt, **options):
        assert (
            mode == "codex"
            and options["search"]
            and "Stop immediately" not in prompt
            and "Use web search" in prompt
        )
        if topic != "no tool":
            yield {"type": "tool", "label": "Web search", "state": "finished"}
        yield {"type": "delta", "text": finding(7)}

    with pytest.raises(ModelError):
        await research(db, "no tool", fake)
    assert not shelf(db)["items"]
    assert await research(db, "paper", fake)
    assert not await research(db, "repeat", fake)


def test_reject_local_or_script():
    for bad in ("http://127.0.0.1/", "javascript:alert(1)", "https://127.0.0.1/"):
        with pytest.raises(ValueError):
            candidate(finding(9).replace("https://example.org/exhibits/9", bad), "Paper")


def test_progress_is_separate_from_final():
    from parallax.engine import VisibleMessages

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
