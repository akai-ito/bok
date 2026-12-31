import json

from fastapi.testclient import TestClient

from parallax import discoveries
from parallax import discovery_media as media
from parallax.api import make_app
from parallax.store import Store

ISBN = "9780000000002"
PAGE = "https://press.example.org/paper"
SHOP = "https://shop.example.org/paper"
COVER = f"https://cdn.example.org/{ISBN}.jpg"


def article():
    return {
        "id": "a",
        "kind": "discovery",
        "title": "Paper Wheels",
        "source": "Paper Press",
        "date": "2026-01-20",
        "body": "A history of the paper wheel.",
        "meta": {
            "state": "new",
            "topic": "private query",
            "why": "private reason",
            "category": "book",
            "link": PAGE,
            "discovery": {
                "images": [],
                "origins": ["private origin"],
                "references": [],
                "followUps": [],
                "book": {
                    "edition": {"isbn": ISBN},
                    "authors": ["A. Author"],
                    "gaps": [media.COVER_GAP, "Some fact"],
                },
            },
        },
    }


def test_find_cover_and_love_are_independent_of_save_and_read(
    tmp_path, monkeypatch, fake_model, onboarded
):
    calls = []

    async def fake(mode, topic, payload, **options):
        assert mode == "codex" and options["search"] and json.loads(payload)["isbn"] == ISBN
        assert (
            "usable image of the exact public subject" in options["instructions"]
            and ISBN not in options["instructions"]
        )
        assert all(x not in payload for x in ("private query", "private origin", "private reason"))
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": [{"url": SHOP}]}
        yield {
            "type": "delta",
            "text": json.dumps({"pages": [{"source": SHOP}, {"source": PAGE + "/unobserved"}]}),
        }

    fake_model(fake)

    async def fetch(url, *, image):
        calls.append(url)
        if image:
            assert url == COVER
            return 320, 490
        if url == SHOP:
            return (
                f'<img src="https://cdn.example.org/9780000000009.jpg"><img src="{COVER}">'.encode()
            )

    monkeypatch.setattr(media.art, "fetch", fetch)
    token = "a" * 40
    app = make_app(tmp_path, token)
    db = app.state.store
    db.put([article()])
    with TestClient(app, headers={"Authorization": "Bearer " + token}) as client:

        def action(name):
            res = client.post("/v1/discoveries/a/" + name, json={})
            assert res.status_code == 200
            return res.json()

        action("love")
        assert db.get("a")["meta"]["state"] == "new"
        action("later")
        action("saved")
        assert action("research?scope=artwork")["found"]
        assert not action("research?scope=artwork")["found"]
        assert calls == [PAGE, SHOP, COVER]
        row = db.get("a")
        saved = db.get(discoveries.identifier("saved", "a"))
        for item in (row, saved):
            meta = item["meta"]
            assert meta["loved"] and meta["reading"] == "later"
            info = meta["discovery"]
            assert info["book"]["gaps"] == ["Some fact"]
            assert info["origins"] == ["private origin"]
            assert info["images"][0]["url"] == COVER
            assert info["images"][0]["source"] == SHOP
        action("unlove")
        assert not db.get(saved["id"])["meta"]["loved"]
        assert db.get("a")["meta"]["state"] == "saved"
        action("hidden")
        assert client.post("/v1/discoveries/a/research?scope=article", json={}).status_code == 404


def test_retries_are_bounded_across_restart_and_skip_private(tmp_path):
    db = Store(tmp_path)
    row = article()
    db.put([row])
    for i, fields in enumerate(
        ({"restricted": True}, {"reading": "hidden"}, {"state": "dismissed"})
    ):
        db.put([row | {"id": str(i), "meta": row["meta"] | fields}])
    assert media.due(db, 10)["id"] == "a"
    assert not media.due(Store(tmp_path), 100)
    assert media.due(db, 22000)["id"] == "a"
    assert media.due(db, 200000)["id"] == "a"
    assert not media.due(db, 1e9)


def test_late_result_does_not_override_owner_or_new_art(tmp_path):
    db = Store(tmp_path)
    row = article()
    db.put([row])
    discoveries.respond(db, "a", "hidden")
    assert not media.apply(db, row, {"url": COVER})
    discoveries.respond(db, "a", "unread")
    assert media.apply(db, row, {"url": COVER})
    assert not media.apply(db, row, {"url": COVER + "other"})
    assert not discoveries.backfill(db, row, article(), "book")


async def test_mixed_programme_and_club_photos(monkeypatch):
    async def fetch(url, *, image):
        if image:
            return 800, 600
        return b"""<title>Clubs at Harbour Park</title>
        <meta property="og:image" content="/other-club.jpg">
        <img alt="Group photo of Sunset Run at Harbour Park" src="/group.jpg">"""

    monkeypatch.setattr(media.art, "fetch", fetch)
    row = article()
    del row["meta"]["discovery"]["book"]
    row["meta"]["category"] = "activity"
    row["title"] = "Sunset Run at Harbour Park"
    assert (await media.inspect(row, PAGE, None))["url"].endswith("/group.jpg")
    row["title"] = "Lakeside Cycling at Harbour Park"
    assert not await media.inspect(row, PAGE, None)


async def test_uncategorised_refresh_keeps_private_context_out_of_research(tmp_path, fake_model):
    db = Store(tmp_path)
    row = article()
    del row["meta"]["category"]
    del row["meta"]["discovery"]["book"]
    db.put([row])
    before = db.get("a")
    focus = "Who designed {{ the wheel }}?"
    subjects = []

    async def fake(mode, topic, payload, **options):
        assert mode == "codex" and options["search"]
        subjects.append(topic)
        public = json.loads(payload)
        assert public["source"] == PAGE and public["public_question"] == focus
        instructions = options["instructions"]
        assert "Recheck the exact public subject" in instructions and focus not in instructions
        for value in ("private query", "private reason", "private origin"):
            assert value not in payload and value not in instructions
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": []}
        yield {"type": "delta", "text": "NONE"}

    fake_model(fake)
    assert not await media.refresh(db, row, focus=focus)
    assert subjects == [row["title"]]
    assert db.get("a") == before


async def test_essay_refresh_preserves_context_and_date(tmp_path, monkeypatch, fake_model):
    async def no_media(*args):
        return None

    monkeypatch.setattr(media, "inspect", no_media)
    db = Store(tmp_path)
    row = article()
    row["meta"]["category"] = "essay"
    del row["meta"]["discovery"]["book"]
    db.put([row])

    async def fake(mode, topic, payload, **options):
        assert "private reason" not in payload and "private query" not in payload
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": [{"url": PAGE}]}
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "essay": {
                        "name": "Paper Wheels",
                        "argument": [{"title": "Wheels", "detail": "Early designs", "url": PAGE}],
                        "publisher": "Paper Press",
                        "url": PAGE,
                        "about": "An updated, longer history of the original paper wheel.",
                        "followUps": ["Who first made one?"],
                    },
                }
            ),
        }

    fake_model(fake)
    assert await media.refresh(db, row)
    current = db.get("a")
    assert current["body"].startswith("An updated")
    assert current["date"] == row["date"]
    assert current["meta"]["discovery"]["origins"] == ["private origin"]
