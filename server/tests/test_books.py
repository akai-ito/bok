import json

import pytest

from parallax import books, discoveries, setup_auth
from parallax.discovery_context import consider, topic_key
from parallax.mail import identifier
from parallax.store import Store, stamp

PAGE = "https://publisher.example.org/books/9780000000002"
LINKS = [{"url": PAGE}]
DATA = {
    "title": "Paper Birds",
    "authors": ["A. Birch", "J. Finch"],
    "about": "Two friends fold models of birds and study the way each wing moves in flight.",
    "edition": {"imprint": "Paper", "isbn": "9780000000002", "url": PAGE},
    "gaps": ["The publisher did not list a price."],
    "sample": "https://publisher.example.org/unseen",
    "followUps": ["How do these wings fold?"],
}


def test_edition_and_links_are_checked():
    with pytest.raises(ValueError):
        books.article(DATA, [])
    with pytest.raises(ValueError):
        books.article(DATA, LINKS, previous={"meta": {"link": PAGE.replace("0002", "0019")}})
    row = books.article(DATA, LINKS)
    book = row["meta"]["discovery"]["book"]
    assert book["authors"] == DATA["authors"] and "sample" not in book
    assert "price" not in book["edition"] and len(book["gaps"]) == 2


async def test_automatic_and_requested_books_keep_going_without_pictures(tmp_path, monkeypatch):
    async def fake(mode, query, prompt, **opts):
        if mode == "studio":
            yield {
                "type": "delta",
                "text": json.dumps(
                    [
                        {
                            "subject": "Paper Birds",
                            "item": 1,
                            "category": "book",
                            "public": True,
                            "why": "In a private exchange.",
                        }
                    ]
                ),
            }
            return
        assert "back-cover" in prompt and "private exchange" not in prompt
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        yield {"type": "delta", "text": json.dumps({"book": DATA})}

    async def unavailable(*args, **kwargs):
        return None

    monkeypatch.setattr(books, "fetch", unavailable)
    manual = await discoveries.research(Store(tmp_path / "manual"), "Paper Birds", fake)
    db = Store(tmp_path)
    setup_auth.save(tmp_path / "setup.json", {"complete": True, "background": True})
    msg = {
        "id": "one",
        "kind": "message",
        "title": "",
        "date": stamp(),
        "body": "Paper Birds",
        "source": "Test",
        "meta": {},
    }
    db.put([msg])
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]}, fake)
    auto = db.get(topic_key("book", "Paper Birds"))
    assert auto["id"] == manual["id"] and auto["body"] == manual["body"]
    assert auto["meta"]["discovery"]["origins"] == ["one"]
    assert "cover" in manual["meta"]["discovery"]["book"]["gaps"][-1]


def test_backfill_preserves_choices_and_saved_identity(tmp_path):
    db = Store(tmp_path)
    row = books.article(DATA, LINKS)
    key = row["id"]
    old = books.article(DATA, LINKS)
    del old["meta"]["discovery"]["book"]
    old["body"] = "Earlier story"
    old["meta"]["discovery"]["origins"] = ["original"]
    db.put([old])
    discoveries.respond(db, key, "saved")
    discoveries.respond(db, key, "read")
    assert books.backfill(db, old, row)
    assert not books.backfill(db, old, row)
    saved = db.get(identifier("saved", key))
    updated = db.get(key)
    assert updated["date"] == old["date"] and updated["meta"]["reading"] == "read"
    assert updated["meta"]["discovery"] == saved["meta"]["discovery"]
    assert saved["body"] == DATA["about"] and saved["meta"]["discovery"]["origins"] == ["original"]
