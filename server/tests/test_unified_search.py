import json
import os
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from parallax import agent, api, memory, store, tools
from parallax.database.settings import save as save_settings
from parallax.mailbox import MailError


@pytest.fixture
def ready(tmp_path):
    save_settings(tmp_path, {"complete": True})
    return tmp_path


def test_global_search_memory_open_and_revision(ready):
    app = api.make_app(ready, "x" * 40)
    db = app.state.store
    root = ready / "memory" / "people"
    root.mkdir(parents=True)
    page = root / "ferry.md"
    page.write_text("# Ferry\n\n" + "a" * 16100 + " seaside pier")
    os.utime(page, (1700000000, 1700000000))
    (root / ".hidden.md").write_text("Ferry")
    (root / "copy.md").symlink_to(page)
    archive = ready / "import"
    archive.mkdir()
    (archive / "unselected.md").write_text("Ferry")
    db.put([record("saved")])
    with TestClient(app, headers={"Authorization": "Bearer " + "x" * 40}) as c:
        resp = c.get("/v1/search?q=ferry&progressive=true")
        batches = [json.loads(s) for s in resp.text.splitlines()]
        assert len(batches) == 2 and batches[-1]["pending"] == []
        hit, second = batches[-1]["items"]
        assert hit["source"] == "Notebook" and second["kind"] == "saved"
        assert hit["meta"]["folder"] == "people"
        assert hit["id"] == "memory-" + hit["meta"]["linked"]
        assert "seaside" in c.get("/v1/search?q=seaside&kind=memory").json()[0]["body"]
        assert all(r["kind"] != "memory" for r in c.get("/v1/search?q=ferry&kind=attach").json())
        assert c.get("/v1/memory/pages/" + hit["meta"]["linked"]).json()["title"] == "Ferry"
    actor = agent.Assistant(ready, db, "test")
    assert "notebook" not in {t["name"] for t in actor.catalog()}
    found = actor.run("search_sources", {"query": "ferry", "limit": 1})
    assert found["items"][0]["id"] == hit["id"] and found["next_offset"] == 1
    last = actor.run("search_sources", {"query": "ferry", "limit": 1, "offset": 1})
    assert last["items"][0]["kind"] == "saved" and last["next_offset"] is None
    assert not tools.search(ready, db, source="memory", start="2024-01-01")["items"]
    [match] = actor.run("search_sources", {"source": "memory", "query": "seaside"})["items"]
    assert "seaside" in match["body"]
    result = actor.run("open_item", {"id": match["id"]})
    rest = actor.run("open_item", {"id": match["id"], "offset": result["next_offset"]})
    assert rest["body"].endswith("seaside pier")
    args = {"title": "Ferry", "body": "Harbour", "revision": rest["revision"], "id": match["id"]}
    assert actor.run("write_page", args)["id"] == match["id"]
    assert memory.read(ready, hit["meta"]["linked"])["body"] == "Harbour"
    with pytest.raises(ValueError):
        actor.run("write_page", args)


def record(kind, **meta):
    return {
        "kind": kind,
        "id": str(uuid4()),
        "title": "A trip",
        "body": "ferry ticket",
        "source": "Example",
        "date": "2031-04-03",
        "meta": meta,
    }


def test_past_bok_only_visible_evidence(ready):
    db = store.Store(ready)
    db.chats.begin("one", "thread", "Take the ferry?")
    db.chats.finish(
        "one", "Yes." + "x" * 500, {"status": "complete", "files": [{"path": "secret"}]}
    )
    db.chats.begin("two", "thread", "ferry pending")
    db.chats.begin("three", "hidden", "ferry archived")
    db.chats.finish("three", "archived", {"status": "complete"})
    db.chats.edit("hidden", archived=True)
    discovery = record("discovery", state="new", link="https://example.org")
    hidden = record("discovery", state="dismissed")
    bookmark = record("discovery", state="saved")
    db.put([record("draft"), record("saved"), discovery, hidden, bookmark])
    result = tools.search(ready, db, "ferry")
    assert sorted(r["kind"] for r in result["items"]) == ["chat", "discovery", "saved", "saved"]
    # A saved article appears exactly once, under Saved, alongside the standalone note.
    assert [r["id"] for r in result["items"] if r["kind"] == "discovery"] == [discovery["id"]]
    assert len({r["id"] for r in result["items"]}) == 4
    [chat] = tools.search(ready, db, "ferry", source="chat")["items"]
    assert chat["id"] == "chat-one"
    opened = tools.open_item(ready, db, chat["id"])
    assert "secret" not in str(opened) and opened["body"].endswith("x" * 500)
    assert "pending" not in opened["body"]
    assert tools.open_item(ready, db, discovery["id"])["link"] == "https://example.org"
    assert not tools.search(ready, db, source="saved", end="2031-04-03")["items"]
    db.chats.edit("thread", archived=True)
    for key in ("chat-one", "chat-two", "chat-three", hidden["id"]):
        with pytest.raises(MailError):
            tools.open_item(ready, db, key)


def test_mail_does_not_crowd_out_other_matches():
    mail = [dict(record("mail"), date=f"2031-04-{day:02}") for day in range(10, 21)]
    notebook = dict(record("memory"), title="Ferry")
    rows = [*mail, notebook, record("event"), record("message")]
    found = tools.page(rows, 4, 0, "ferry")
    assert [r["kind"] for r in found[:2]] == ["memory", "mail"]
    assert {r["kind"] for r in found[2:]} == {"event", "message"}
    assert tools.page(rows, 20, 4, "ferry") == list(reversed(mail[:-1]))
    assert tools.page(rows, 4, 0, "") == list(reversed(mail[-4:]))
