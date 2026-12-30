import json

import pytest

from parallax import discoveries, restaurants, setup_auth
from parallax.discovery_context import consider
from parallax.mail import identifier
from parallax.store import Store, stamp

SITE = "https://bakery.example.org/"
REVIEW = "https://www.tripadvisor.co.uk/Restaurant_Review-example"
RATING = {
    "provider": "Tripadvisor",
    "score": 4.2,
    "count": 76,
    "scale": 5,
    "url": REVIEW,
    "address": "10, Wharf St, York",
}
BRANCH = {
    "area": "North Bank",
    "address": "10 Wharf Street, York",
    "url": SITE,
    "ratings": [RATING],
    "menu": SITE + "menu",
    "menuSource": SITE + "menu",
    "menuLabel": "Eat in",
    "service": ["Eat in"],
    "dishes": [{"name": "Rye", "description": "Bread", "price": "£4"}],
    "hours": [{"days": "Monday", "times": "9 to 5"}],
    "hoursUrl": SITE,
}
DATA = {
    "name": "Birch Bakery",
    "url": SITE,
    "cuisine": "Bakery",
    "about": "Sourdough rye loaves from a small bakery with a wood-fired oven.",
    "branches": [BRANCH, BRANCH | {"area": "Old Town", "address": "42 Market Road, York"}],
}
LINKS = [{"url": url} for url in [SITE, REVIEW, SITE + "menu"]]


def test_rating_requires_own_provider_branch_and_web_evidence():
    row = restaurants.article(DATA, LINKS)
    a, b = row["meta"]["discovery"]["restaurant"]["branches"]
    assert a["ratings"][0]["score"] == 4.2 and not b["ratings"]
    assert a["dishes"][0]["price"] == "£4"
    changed = BRANCH | {
        "ratings": [
            RATING | {"provider": "OpenTable"},
            RATING | {"count": 0},
            RATING | {"provider": "Uber Eats"},
            RATING | {"score": 7},
        ]
    }
    assert not restaurants.location(changed, {SITE, REVIEW})["ratings"]
    with pytest.raises(ValueError):
        restaurants.article(DATA, [])
    incomplete = restaurants.location(BRANCH, {SITE})
    assert not incomplete["ratings"] and not incomplete["dishes"] and not incomplete.get("menu")
    assert incomplete["hours"]


def test_delivery_never_supplies_visit_hours_or_prices():
    platform = "https://deliveroo.co.uk/food"
    raw = BRANCH | {
        "menu": platform,
        "menuSource": platform,
        "hoursUrl": platform,
        "service": ["Delivery"],
    }
    branch = restaurants.location(raw, {SITE, platform})
    assert not branch.get("menu") and not branch["hours"]
    assert "price" not in branch["dishes"][0] and branch["service"] == ["Delivery"]


async def test_both_paths_and_refresh_use_local_clue_only(tmp_path, monkeypatch):
    db = Store(tmp_path)
    setup_auth.save(tmp_path / "setup.json", {"complete": True, "background": True})

    async def runner(mode, query, prompt, **opts):
        if mode == "studio":
            yield {
                "type": "delta",
                "text": json.dumps(
                    [
                        {
                            "item": 1,
                            "category": "restaurant",
                            "subject": "Birch Bakery",
                            "public": True,
                            "why": "Private reason.",
                        }
                    ]
                ),
            }
            return
        assert (
            "restaurant" in prompt and "Old Town" not in prompt and "Private reason" not in prompt
        )
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        yield {"type": "delta", "text": json.dumps({"restaurant": DATA})}

    async def no_photo(*args, **kwargs):
        return None

    monkeypatch.setattr(restaurants.art, "fetch", no_photo)
    msg = {
        "kind": "message",
        "id": "one",
        "title": "",
        "date": stamp(),
        "body": "Birch Bakery in Old Town",
        "source": "Example",
        "meta": {},
    }
    db.put([msg])
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]}, runner)
    manual = await discoveries.research(Store(tmp_path / "manual"), "Birch Bakery", runner)
    auto = db.get(manual["id"])
    info = auto["meta"]["discovery"]["restaurant"]
    assert info["preferred"] == info["branches"][1]["id"]
    assert "preferred" not in manual["meta"]["discovery"]["restaurant"]
    discoveries.respond(db, auto["id"], "saved")
    discoveries.respond(db, auto["id"], "read")
    assert await restaurants.refresh(db, auto, runner)
    refreshed = db.get(auto["id"])
    assert refreshed["date"] == auto["date"] and refreshed["meta"]["reading"] == "read"
    assert (
        refreshed["meta"]["discovery"]
        == db.get(identifier("saved", auto["id"]))["meta"]["discovery"]
    )
    assert refreshed["meta"]["discovery"]["origins"] == ["one"]


async def test_real_gallery_needs_matching_publisher_and_discovered_menu(monkeypatch):
    async def fetch(url, *, image):
        if image:
            return (700, 400)
        return b"""<title>Birch Bakery</title><a href="/menu">Menu</a>
            <img alt="main highlight image" src="/cake.jpg">
            <img alt="gallery image 0" src="/buns.jpg">
            <img alt="gallery image 1" src="/buns.jpg">
            <img alt="logo" src="/logo.jpg">"""

    monkeypatch.setattr(restaurants.art, "fetch", fetch)
    links = [{"url": SITE}]
    row = restaurants.article(DATA, links)
    await restaurants.finish(row, DATA, links)
    details = row["meta"]["discovery"]
    assert details["restaurant"]["branches"][0]["menu"] == SITE + "menu"
    assert [pic["url"] for pic in details["images"]] == [SITE + "cake.jpg", SITE + "buns.jpg"]
