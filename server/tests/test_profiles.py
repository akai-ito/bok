import json
from copy import deepcopy

import pytest

from parallax import discoveries, profile_media
from parallax import profile_research as profiles
from parallax.database.settings import save as save_settings
from parallax.discovery_context import consider
from parallax.mail import identifier
from parallax.store import Store, stamp

SOURCE = "https://catalogue.example.org/"
LINKS = [{"url": SOURCE}]
ABOUT = {"about": "A small workshop makes boxes for field recordings.", "url": SOURCE}
MAKER = {"title": "Cedar Works", "detail": "Maker of the recorder", "url": SOURCE}
PRODUCT = {"title": "Elm Recorder", "detail": "A pocket recorder", "url": SOURCE}
COMPANY = {**ABOUT, "name": "Cedar Works", "products": [PRODUCT]}
TECH = {**ABOUT, "name": "Elm Recorder", "maker": MAKER}


@pytest.mark.parametrize(("kind", "data"), [("company", COMPANY), ("technology", TECH)])
async def test_profiles_from_requests_and_context(tmp_path, monkeypatch, kind, data, fake_model):
    db = Store(tmp_path)
    save_settings(tmp_path, {"complete": True, "background": True})

    async def runner(mode, query, payload, **opts):
        if mode == "studio":
            yield {
                "type": "delta",
                "text": json.dumps(
                    [
                        {
                            "item": 1,
                            "subject": data["name"],
                            "category": kind,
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
            yield {"type": "delta", "text": json.dumps({"research": kind})}
            return
        assert "about" in opts["instructions"] and kind in opts["instructions"]
        assert data["name"] in payload and data["name"] not in opts["instructions"]
        yield {"type": "delta", "text": json.dumps({kind: data})}

    fake_model(runner)

    async def missing(*args, **kwargs):
        return None

    monkeypatch.setattr(profile_media.art, "fetch", missing)
    monkeypatch.setattr(profile_media.art, "publisher_art", missing)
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
    assert kind in db.get(key)["meta"]["discovery"] and kind in manual["meta"]["discovery"]
    discoveries.respond(db, key, "saved")
    discoveries.respond(db, key, "later")
    before = db.get(key)
    new = await profiles.research(db, data["name"], kind, previous=before)
    assert discoveries.backfill(db, before, new, kind)
    after = db.get(key)
    assert after["meta"]["reading"] == "later" and after["meta"]["discovery"]["origins"] == ["one"]
    assert db.get(identifier("saved", key))["meta"]["discovery"] == after["meta"]["discovery"]


def test_only_exact_visible_connections_are_joined_on_read(tmp_path):
    db = Store(tmp_path)
    c = profiles.Company.article(COMPANY, LINKS)
    t = profiles.Technology.article(TECH, LINKS)
    db.put([c, t])

    def related():
        return {
            r["id"]: r["meta"]["discovery"].get("relatedProfiles", [])
            for r in discoveries.shelf(db)["items"]
        }

    links = related()
    assert links[c["id"]][0]["id"] == t["id"] and links[t["id"]][0]["role"] == "maker"
    assert "relatedProfiles" not in db.get(t["id"])["meta"]["discovery"]
    discoveries.respond(db, c["id"], "hidden")
    assert not any(related().values())
    alt = deepcopy(t)
    alt["id"] = "another"
    c["meta"]["discovery"]["company"]["products"] = []
    t["meta"]["discovery"]["technology"].pop("maker")
    alt["meta"]["discovery"]["technology"].pop("maker")
    c["meta"]["discovery"]["company"]["connections"] = [PRODUCT | {"kind": "technology"}]
    profiles.connect([c, t, alt])
    assert not c["meta"]["discovery"]["relatedProfiles"]
    alt["meta"]["restricted"] = True
    profiles.connect([c, t, alt])
    assert c["meta"]["discovery"]["relatedProfiles"][0]["id"] == t["id"]
    assert "relatedProfiles" not in alt["meta"]["discovery"]


def test_finance_requires_reconciliation_and_evidence():
    data = {
        "currency": "GBP",
        "unit": "million",
        "period": "2025",
        "url": SOURCE,
        "revenue": 120,
        "priorRevenue": 100,
        "grossProfit": 30,
        "segments": [
            {"title": "Hardware", "revenue": 100, "cost": 85},
            {"title": "Service", "revenue": 20, "cost": 5},
        ],
    }

    def finance():
        return profiles.financials(data, profiles.Evidence(LINKS))

    assert finance()["growth"] == 20 and finance()["segments"][0]["grossProfit"] == 15
    data["grossProfit"] = 20
    assert "grossProfit" not in finance()
    data["revenue"] = 300
    assert "segments" not in finance()
    data["url"] = SOURCE + "unseen"
    assert not finance()


async def test_media_requires_source_and_keeps_previous_cover(monkeypatch):
    data = TECH | {
        "samples": [
            PRODUCT | {"audio": SOURCE + "one.wav"},
            PRODUCT | {"audio": SOURCE + "two.wav"},
        ],
        "examples": [PRODUCT],
        "alternatives": [PRODUCT | {"url": SOURCE + "unseen"}],
    }

    async def fetch(url, *, image):
        if image:
            return (640, 420)
        return b'<audio src="/one.wav"></audio><img src="/front.jpg?name=Recorder" alt="Elm Recorder front"><img src="/rear.jpg" alt="Elm Recorder back">'

    monkeypatch.setattr(profile_media.art, "fetch", fetch)
    old = profiles.Technology.article(TECH, LINKS)
    old["meta"]["discovery"]["images"] = [{"url": SOURCE + "old.jpg"}]
    row = await profile_media.illustrate(profiles.Technology.article(data, LINKS), old)
    details = row["meta"]["discovery"]
    t = details["technology"]
    assert len(t["samples"]) == 1 and not t["alternatives"] and t["gaps"]
    assert t["examples"][0]["views"][0]["url"] == SOURCE + "rear.jpg"
    assert details["images"] == old["meta"]["discovery"]["images"]


def test_cited_mentions_do_not_imply_ownership():
    c = profiles.Company.article(COMPANY | {"products": [], "finding": PRODUCT}, LINKS)
    t = profiles.Technology.article(ABOUT | {"name": PRODUCT["title"]}, LINKS)
    profiles.connect([c, t])
    assert c["meta"]["discovery"]["relatedProfiles"][0]["role"] == "mentions"
    assert t["meta"]["discovery"]["relatedProfiles"][0]["role"] == "mentionedBy"
    c["meta"]["discovery"]["company"]["finding"]["title"] += "s"
    profiles.connect([c, t])
    assert not c["meta"]["discovery"]["relatedProfiles"]


def test_heading_in_same_document_preserves_anchor_without_matching_another_page():
    evidence = profiles.ProfileEvidence([{"url": SOURCE + "report.pdf#page=1"}, *LINKS])
    assert evidence.cite(SOURCE + "report.pdf", "Report")
    assert evidence.cite(SOURCE + "#start", "Heading") == SOURCE + "#start"
    assert not evidence.cite(SOURCE + "missing#start", "Other")
    assert not evidence.cite(SOURCE + "#/other", "Route")
    assert not evidence.cite(SOURCE + "?token=abc#start", "Private")
