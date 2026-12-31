import json

import pytest

from parallax import books, discoveries
from parallax.database.settings import save as save_settings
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


async def test_automatic_and_requested_books_keep_going_without_pictures(
    tmp_path, monkeypatch, fake_model
):
    async def fake(mode, query, payload, **opts):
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
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        if "public_topic" in json.loads(payload):
            yield {"type": "delta", "text": json.dumps({"research": "book"})}
            return
        assert "exact edition page" in opts["instructions"] and "private exchange" not in payload
        yield {"type": "delta", "text": json.dumps({"book": DATA})}

    fake_model(fake)

    async def unavailable(*args, **kwargs):
        return None

    monkeypatch.setattr(books, "fetch", unavailable)
    manual = await discoveries.research(Store(tmp_path / "manual"), "Paper Birds")
    db = Store(tmp_path)
    save_settings(tmp_path, {"complete": True, "background": True})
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
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]})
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


def test_related_reading_requires_distinct_checked_books():
    url = "https://other.example.org/swifts"
    choice = {
        "role": "Go deeper",
        "title": "Flight",
        "authors": ["N. Swift"],
        "connection": "This one follows real birds in a wind tunnel.",
        "url": url,
    }
    data = DATA | {
        "related": [
            dict(choice, title="PAPER BIRDS"),
            dict(choice, url=PAGE),
            dict(choice, url="https://other.example.org/unseen"),
            dict(choice, url="file:///untrusted"),
            choice,
            choice,
        ],
        "startingPoint": "Start here for paper models you can fold as you read.",
    }
    row = books.article(data, LINKS + [{"url": url}])
    book = row["meta"]["discovery"]["book"]
    assert book["related"] == [choice] and book["startingPoint"] == data["startingPoint"]
    assert "subtitle" not in book
    without = books.article(data, LINKS)["meta"]["discovery"]["book"]
    assert not without["related"] and "separate source" in without["gaps"][-1]


async def test_refresh_researches_again_without_sending_origins(tmp_path, monkeypatch, fake_model):
    db = Store(tmp_path)
    prior = books.article(DATA, LINKS)
    prior["meta"].update(why="Private message")
    prior["meta"]["discovery"]["origins"] = ["private-id"]
    db.put([prior])
    calls = []

    async def runner(mode, query, payload, **options):
        assert (
            query == DATA["title"]
            and json.loads(payload)["edition"] == PAGE
            and "startingPoint" in options["instructions"]
        )
        assert "Private message" not in payload and "private-id" not in payload
        calls.append(query)
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        data = dict(DATA, startingPoint=f"New judgement {len(calls)}")
        yield {"type": "delta", "text": json.dumps({"book": data})}

    fake_model(runner)

    async def unavailable(*args, **kwargs):
        return None

    monkeypatch.setattr(books, "fetch", unavailable)
    assert await books.refresh(db, prior)
    fresh = db.get(prior["id"])
    assert not books.backfill(db, prior, prior)
    assert await books.refresh(db, fresh)
    updated = db.get(prior["id"])
    assert updated["meta"]["discovery"]["book"]["startingPoint"] == "New judgement 2"
    assert updated["meta"]["discovery"]["origins"] == ["private-id"]
    discoveries.respond(db, prior["id"], "hidden")
    assert not await books.refresh(db, db.get(prior["id"]))
    assert len(calls) == 2
