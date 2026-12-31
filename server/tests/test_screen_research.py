import json

import pytest

from parallax import discoveries, festivals, films, screen_research
from parallax.database.settings import save as save_settings
from parallax.discovery_context import consider
from parallax.mail import identifier
from parallax.models import ModelError
from parallax.store import Store, stamp

PAGE = "https://public.example.org/"
LINKS = [{"url": PAGE}]
BASE = {"url": PAGE, "about": "A pianist in a seaside town.", "followUps": ["Where next?"]}
FEST = {
    **BASE,
    "name": "Low Tide Festival",
    "place": "The pier",
    "edition": {"year": 2029, "start": "2029-07-19", "url": PAGE, "tickets": PAGE + "unseen"},
    "programme": {
        "year": 2028,
        "label": "Concerts",
        "url": PAGE,
        "picks": [
            {"title": "Piano at dawn", "url": PAGE, "credit": "The Quartet"},
            {"title": "Encore", "url": PAGE + "absent"},
        ],
    },
    "entries": {
        "year": 2029,
        "url": PAGE,
        "deadlines": [{"date": "2022-02-14"}, {"date": "2028-10-04"}],
    },
}
MOVIE = {
    **BASE,
    "name": "Tides",
    "kind": "movie",
    "trailer": PAGE + "unseen",
    "watch": [{"title": "Ocean", "offer": "Rental", "url": PAGE}],
    "related": [{"title": "Another", "connection": "Piano", "url": PAGE + "?groupWatchId=abc"}],
}


def test_edition_separate_from_music_programme_and_competition():
    f = festivals.article(FEST, LINKS)["meta"]["discovery"]["festival"]
    assert f["edition"]["year"] == 2029 and not f["edition"]["tickets"]
    assert f["programme"]["year"] == 2028 and len(f["programme"]["picks"]) == 1
    assert f["programme"]["picks"][0]["credit"] == "The Quartet"
    assert len(f["entries"]["deadlines"]) == 1 and f["gaps"]
    old = festivals.edition(
        {"year": 2001, "start": "2001-03-25", "url": PAGE, "tickets": PAGE},
        screen_research.Evidence(LINKS),
    )
    assert old["tickets"] is None


def test_film_drops_unobserved_trailer_partial_order_and_invitation():
    order = [{"title": "One", "url": PAGE + "missing"}, {"title": "Two", "url": PAGE}]
    f = films.article(
        MOVIE | {"kind": "collection", "order": order},
        LINKS + [{"url": MOVIE["related"][0]["url"]}],
    )["meta"]["discovery"]["film"]
    assert not f["trailer"] and not f["order"] and not f["related"]
    assert f["watch"][0]["offer"] == "Rental"


@pytest.mark.parametrize(("module", "data"), [(festivals, FEST), (films, MOVIE)])
async def test_both_paths_and_saved_backfill(tmp_path, monkeypatch, module, data, fake_model):
    db = Store(tmp_path)
    save_settings(tmp_path, {"complete": True, "background": True})
    c = module.CATEGORY

    async def runner(mode, query, payload, **opts):
        if mode == "studio":
            yield {
                "type": "delta",
                "text": json.dumps(
                    [
                        {
                            "item": 1,
                            "subject": data["name"],
                            "category": c,
                            "public": True,
                            "why": "Private reason.",
                        }
                    ]
                ),
            }
            return
        assert "Private reason" not in payload
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        if "public_topic" in json.loads(payload):
            yield {"type": "delta", "text": json.dumps({"research": c})}
            return
        public = json.loads(payload)
        assert ("supplied programme picks" in opts["instructions"]) == (
            "programmeToRecheck" in public
        )
        assert ("Preserve the scope of the original film" in opts["instructions"]) == (
            "format" in public
        )
        yield {"type": "delta", "text": json.dumps({c: data})}

    fake_model(runner)

    async def missing(*args, **kwargs):
        return None

    monkeypatch.setattr(screen_research.art, "fetch", missing)
    msg = {
        "id": "one",
        "kind": "message",
        "title": "",
        "body": data["name"],
        "date": stamp(),
        "meta": {},
        "source": "Example",
    }
    db.put([msg])
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]})
    manual = await discoveries.research(Store(tmp_path / "request"), data["name"])
    key = manual["id"]
    auto = db.get(key)
    assert c in auto["meta"]["discovery"] and c in manual["meta"]["discovery"]
    discoveries.respond(db, key, "saved")
    discoveries.respond(db, key, "later")
    before = db.get(key)
    new = await screen_research.research(db, data["name"], module, previous=before)
    assert discoveries.backfill(db, before, new, c)
    after = db.get(key)
    assert after["meta"]["reading"] == "later" and after["meta"]["discovery"]["origins"] == ["one"]
    assert db.get(identifier("saved", key))["meta"]["discovery"] == after["meta"]["discovery"]


async def test_recheck_requires_both_confirmation_and_recorded_activity(tmp_path, fake_model):
    async def runner(*args, **kwargs):
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": []}
        yield {"type": "delta", "text": json.dumps([PAGE])}

    fake_model(runner)
    with pytest.raises(ModelError):
        await screen_research.verify(Store(tmp_path), films, MOVIE, [])


async def test_art_must_belong_to_the_exact_work(monkeypatch):
    async def fetch(url, *, image):
        if image:
            return (800, 400)
        return b'<title>Piano at dawn</title><img src="/logo.jpg"><img src="/piano-at-dawn.jpg">'

    monkeypatch.setattr(screen_research.art, "fetch", fetch)
    first = festivals.article(FEST, LINKS)
    first["meta"]["discovery"]["images"] = [{"url": PAGE + "lead.jpg"}]
    new = await screen_research.finish(festivals.article(FEST, LINKS), first)
    d = new["meta"]["discovery"]
    assert d["images"] == first["meta"]["discovery"]["images"]
    assert d["festival"]["programme"]["picks"][0]["art"]["url"] == PAGE + "piano-at-dawn.jpg"
