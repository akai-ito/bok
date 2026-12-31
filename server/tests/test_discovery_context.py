"""Private contextual discovery. Local and web calls use scripted streams."""

import asyncio
import json
from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient

from parallax import api, attention, discoveries
from parallax.database.settings import save as save_settings
from parallax.discovery_context import consider, evidence
from parallax.prompts import RESEARCH, TASK
from parallax.store import Store, stamp

BASE = "https://museum.example.org/"
SUBJECT = "Paper Wheels"


def topic(subject=SUBJECT, **values):
    return {
        "subject": subject,
        "category": "essay",
        "item": 1,
        "public": True,
        "why": "A private local reason.",
        **values,
    }


def entry(subject=SUBJECT):
    return {
        "title": subject,
        "hook": "A simple optical experiment",
        "publisher": "Workshop",
        "body": "A wheel with narrow slits makes the successive drawings appear to move.",
        "url": BASE + "wheel",
        "references": [
            {"title": "Instructions", "url": BASE + "guide"},
            {"title": "Not read", "url": BASE + "unknown"},
        ],
        "images": [
            {"title": "Wheel", "url": BASE + "image.jpg", "source": BASE + "wheel"},
            {"title": "Unverified", "url": BASE + "unseen.jpg", "source": BASE + "wheel"},
        ],
        "followUps": ["How can I build one?"],
    }


def exchange(
    db, key="one", body="Private conversation about Paper Wheels.", kind="message", **meta
):
    item = {
        "id": key,
        "kind": kind,
        "title": "Private room",
        "source": "Example",
        "date": stamp(),
        "body": body,
        "meta": {"speaker": "Private visitor", "outgoing": False, **meta},
    }
    db.put([item])
    return {"new": [attention.excerpt(db, item, 2000)]}


class Research:
    def __init__(self, *picks):
        self.picks = picks
        self.web = []
        self.studio = []
        self.links = [{"url": BASE + s} for s in ("wheel", "guide", "image.jpg")]

    async def __call__(self, mode, query, payload, **opts):
        assert not opts.get("assistant")
        if mode == "studio":
            assert opts["structured"] and not opts["search"]
            assert opts["base_instructions"] == TASK
            assert "Privately choose public subjects" in opts["instructions"]
            assert "Private notebook" not in opts["instructions"]
            self.studio.append(payload)
            yield {"type": "delta", "text": json.dumps(self.picks)}
            return
        assert mode == "codex" and opts["search"]
        assert "private" not in query.lower()
        assert opts["base_instructions"] == RESEARCH
        for part in (payload, opts["instructions"]):
            assert "Private conversation" not in part and "Private room" not in part
            assert "Private visitor" not in part and "private local" not in part
            assert "Private notebook" not in part
        self.web.append(query)
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": self.links}
        source = entry(query)
        if "optional public citations" in opts["instructions"]:
            yield {"type": "delta", "text": "[]"}
            return
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "essay": {
                        "name": query,
                        "about": source["body"],
                        "url": source["url"],
                        "publisher": source["publisher"],
                        "argument": [
                            {"title": query, "detail": source["body"], "url": source["url"]}
                        ],
                        "evidence": [
                            {**source["references"][0], "detail": "An illustrated guide."}
                        ],
                        "followUps": source["followUps"],
                    }
                }
            ),
        }


@pytest.fixture
def db(tmp_path, monkeypatch):
    async def inspect(row, page, direct):
        return entry()["images"][0]

    monkeypatch.setattr("parallax.discovery_media.inspect", inspect)
    save_settings(tmp_path, {"complete": True, "background": True})
    return Store(tmp_path)


async def test_multiple_public_subjects_keep_private_context_and_sources(db, tmp_path, fake_model):
    directory = tmp_path / "memory"
    directory.mkdir()
    (directory / "guide.md").write_text("# Discovery preferences\n\nPrivate notebook")
    runner = Research(topic(), topic("Paper Birds"))
    fake_model(runner)
    state = exchange(db, body="Private conversation about Paper Wheels and Paper Birds")
    before = db.get("one")
    await consider(tmp_path, db, state)
    assert runner.web == [SUBJECT, "Paper Birds"]
    assert "Private notebook" in runner.studio[0]
    assert db.get("one") == before
    result = discoveries.shelf(db)
    assert len(result["items"]) == 2
    for row in result["items"]:
        assert row["meta"]["category"] == "essay"
        context = row["meta"]["discovery"]
        assert context["origins"] == ["one"] and row["meta"]["why"] == "A private local reason."
        assert context["references"] == entry()["references"][:1]
        assert context["images"] == entry()["images"][:1]
        assert context["followUps"] == entry()["followUps"]
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()
        assert not conn.execute("SELECT 1 FROM turns").fetchone()


async def test_repeats_reuse_context_without_resurfacing_and_dismissal_wins(
    db, tmp_path, fake_model
):
    runner = Research(topic())
    fake_model(runner)
    await consider(tmp_path, db, exchange(db))
    first = discoveries.shelf(db)["items"][0]
    await consider(tmp_path, db, exchange(db, "two", kind="mail"))
    assert runner.web == [SUBJECT]
    assert discoveries.shelf(db, ["two"])["items"][0]["date"] == first["date"]
    assert discoveries.respond(db, first["id"], "dismissed")
    runner.picks = (topic(changed=True),)
    await consider(tmp_path, db, exchange(db, "three"))
    assert not discoveries.shelf(db, ["one", "two", "three"])["items"] and runner.web == [SUBJECT]


async def test_nothing_sent_for_private_or_unrelated_text(db, tmp_path, fake_model):
    runner = Research(
        topic("Missing Name"),
        topic("Private visitor"),
        topic("User@host"),
        topic("123456"),
        topic(public=False),
        topic("OnlyInsideQuery"),
    )
    fake_model(runner)
    state = exchange(
        db, body="Private visitor via User@host 123456 https://example.org/doc?q=OnlyInsideQuery"
    )
    await consider(tmp_path, db, state)
    assert not runner.web and not discoveries.shelf(db)["items"]
    for fields in ({"outgoing": True}, {"self_chat": True}, {"blocked": True}, {"isDraft": True}):
        await consider(tmp_path, db, exchange(db, **fields))
    state = exchange(db)
    with db.db() as conn:
        conn.execute("DELETE FROM messages WHERE id='one'")
    await consider(tmp_path, db, state)
    save_settings(tmp_path, {"complete": True, "background": False})
    await consider(tmp_path, db, exchange(db))
    assert len(runner.studio) == 1


async def test_worker_survives_malformed_request_and_suppresses_unverified_sources(
    db, tmp_path, fake_model
):
    runner = Research(topic())
    runner.links = []
    fake_model(runner)
    q = asyncio.Queue()
    task = asyncio.create_task(discoveries.worker(tmp_path, db, q))
    try:
        q.put_nowait({})
        q.put_nowait(exchange(db))
        await asyncio.wait_for(q.join(), 2)
        assert not discoveries.shelf(db)["items"]
        runner.links = [{"url": BASE + "wheel"}]
        q.put_nowait(exchange(db, "two"))
        await asyncio.wait_for(q.join(), 2)
        assert discoveries.shelf(db, ["two"])["items"]
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task


def test_bad_media_and_embedded_links_rejected():
    with pytest.raises(ValueError):
        evidence(
            json.dumps(
                entry()
                | {"body": "A factual description with an [unverified](https://example.org/) link."}
            ),
            [{"url": BASE + "wheel"}],
        )
    assert evidence("NONE", []) is None


def test_origin_query_handles_multiple_ids_and_hidden_entries(db, tmp_path):
    row = evidence(json.dumps(entry()), [{"url": BASE + "wheel"}])
    row["id"] = "sample"
    row["meta"]["discovery"]["origins"] = ["first", "second"]
    row["meta"].update(why="Connection to the topic", topic=SUBJECT)
    db.put([row])
    with TestClient(
        api.make_app(tmp_path, "s" * 40), headers={"Authorization": "Bearer " + "s" * 40}
    ) as client:
        assert client.get("/v1/discoveries?origins=first,second").json() == {
            "items": [row | {"meta": row["meta"] | {"reading": "unread", "loved": False}}],
        }
        assert client.get("/v1/discoveries?origin=other").json()["items"] == []
        assert (
            client.get(
                "/v1/discoveries", params={"origins": ",".join(str(i) for i in range(61))}
            ).status_code
            == 422
        )
        assert client.post("/v1/discoveries/sample/saved", json={}).status_code == 200
        assert db.search("", "saved", 1, 0)[0]["meta"]["discovery"] == row["meta"]["discovery"]


def test_read_later_and_hidden_can_be_reversed_independently_from_save(db, tmp_path):
    from parallax.discovery_context import attach

    row = evidence(json.dumps(entry()), [{"url": BASE + "wheel"}])
    row["meta"].update(why="Connection to the topic", topic=SUBJECT)
    attach(db, "sample", ["one"], row)
    with TestClient(
        api.make_app(tmp_path, "s" * 40), headers={"Authorization": "Bearer " + "s" * 40}
    ) as client:
        for action in ["later", "saved", "read", "hidden", "unread"]:
            assert client.post("/v1/discoveries/sample/" + action, json={}).status_code == 200
            if action == "saved":
                assert db.get("sample")["meta"]["reading"] == "later"
                continue
            attach(db, "sample", ["two"], evidence(json.dumps(entry()), [{"url": BASE + "wheel"}]))
            updated = client.get("/v1/discoveries").json()["items"][0]["meta"]
            assert updated["reading"] == action
            if action != "later":
                assert updated["state"] == "saved"
            assert updated["discovery"]["origins"] == ["one", "two"]


class Changes(Research):
    def __init__(self, *picks):
        super().__init__(*picks)
        self.news = {
            "date": datetime.now(UTC).date().isoformat(),
            "title": "A new edition",
            "body": "A new edition of the illustrated book adds a chapter about printmaking.",
            "url": BASE + "wheel",
            "references": entry()["references"],
        }

    async def __call__(self, mode, query, payload, **opts):
        if mode == "studio":
            async for result in super().__call__(mode, query, payload, **opts):
                yield result
            return
        assert opts["search"] and "AFTER" in opts["instructions"]
        assert json.loads(payload)["after"] == "2023-01-01"
        assert "Private" not in payload and "private local reason" not in payload
        self.web.append(query)
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": self.links}
        yield {"type": "delta", "text": json.dumps(self.news) if self.news else "NONE"}


@pytest.mark.parametrize(
    "status,after", [("read", "unread"), ("later", "later"), ("hidden", "hidden")]
)
async def test_dated_change_keeps_original_and_respects_reader(
    db, tmp_path, status, after, fake_model
):
    fake_model(Research(topic(priority=2)))
    await consider(tmp_path, db, exchange(db))
    first = discoveries.shelf(db)["items"][0]
    key = first["id"]
    assert first["meta"]["priority"] == 2
    with db.db() as conn:
        conn.execute("UPDATE discoveries SET date='2023-01-01T12:00:00+00:00' WHERE id=?", (key,))
    discoveries.respond(db, key, status)
    discoveries.respond(db, key, "saved")
    runner = Changes(topic(changed=True))
    fake_model(runner)
    item = exchange(db, "later")
    await consider(tmp_path, db, item)
    await consider(tmp_path, db, item)
    result = db.get(key)
    m = result["meta"]
    assert result["body"] == first["body"]
    assert m["reading"] == after and m["state"] == "saved"
    assert m["discovery"]["origins"] == ["one", "later"]
    saved = db.search("", "saved", 1, 0)[0]["meta"]
    assert saved["reading"] == after and saved.get("updates") == m.get("updates")
    if status == "hidden":
        assert not runner.web and "updates" not in m
    else:
        assert runner.web == [SUBJECT]
        assert len(m["updates"]) == 1
        assert m["updates"][0]["sources"] == runner.news["references"][:1]
        assert m["updates"][0]["link"] == runner.news["url"]


@pytest.mark.parametrize("case", ["old", "future", "unsupported", "uncertain"])
async def test_failed_change_cannot_resurface_or_replace_article(db, tmp_path, case, fake_model):
    fake_model(Research(topic()))
    await consider(tmp_path, db, exchange(db))
    key = discoveries.shelf(db)["items"][0]["id"]
    assert discoveries.respond(db, key, "read")
    with db.db() as conn:
        conn.execute("UPDATE discoveries SET date='2023-01-01T12:00:00+00:00' WHERE id=?", (key,))
    runner = Changes(topic(changed=True))
    fake_model(runner)
    if case == "old":
        runner.news["date"] = "2022-01-01"
    if case == "future":
        runner.news["date"] = "2999-01-01"
    if case == "unsupported":
        runner.links = []
    if case == "uncertain":
        runner.news = None
    await consider(tmp_path, db, exchange(db, "again"))
    result = db.get(key)
    assert result["date"].startswith("2023-01-01") and result["body"] == entry()["body"]
    assert result["meta"]["reading"] == "read" and "updates" not in result["meta"]
    assert result["meta"]["discovery"]["origins"] == ["one", "again"]


def test_more_public_names_without_speaker_or_url_only_clues():
    from parallax.discovery_context import select

    names = [
        "Cafe Atlas",
        "Rose Park",
        "Moss Hall",
        "Nina Coffee",
        "Sand Hill",
        "Paper Press",
        "Rye Music",
        "Art Forum",
    ]
    inputs = [
        {
            "title": "",
            "text": ", ".join(names).replace("Cafe", "Café")
            + " https://example.org/?name=ExampleName",
            "speaker": "Zoé",
        }
    ]
    subjects = ["Zoe", "ExampleName", *names]
    result = list(select(json.dumps([topic(name) for name in subjects]), inputs))
    assert [v.subject for v in result] == names
    assert discoveries.Brief(topic="Up").topic == "Up"
