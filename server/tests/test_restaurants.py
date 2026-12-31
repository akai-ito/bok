import json

import pytest

from parallax import discoveries, restaurants
from parallax.database.settings import save as save_settings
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


async def test_both_paths_and_refresh_use_local_clue_only(tmp_path, monkeypatch, fake_model):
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
                            "category": "restaurant",
                            "subject": "Birch Bakery",
                            "public": True,
                            "why": "Private reason.",
                        }
                    ]
                ),
            }
            return
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        if "public_topic" in json.loads(payload):
            yield {"type": "delta", "text": json.dumps({"research": "restaurant"})}
            return
        assert (
            "restaurant" in opts["instructions"]
            and "Old Town" not in payload
            and "Private reason" not in payload
        )
        yield {"type": "delta", "text": json.dumps({"restaurant": DATA})}

    fake_model(runner)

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
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]})
    manual = await discoveries.research(Store(tmp_path / "manual"), "Birch Bakery")
    auto = db.get(manual["id"])
    info = auto["meta"]["discovery"]["restaurant"]
    assert info["preferred"] == info["branches"][1]["id"]
    assert "preferred" not in manual["meta"]["discovery"]["restaurant"]
    discoveries.respond(db, auto["id"], "saved")
    discoveries.respond(db, auto["id"], "read")
    assert await restaurants.refresh(db, auto)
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


def test_verified_alternate_name_and_address_link_both_ways(tmp_path):
    from parallax import guides

    alias = {"name": "Boulangerie du Quai", "url": SITE + "guide"}
    food = restaurants.article(
        DATA | {"aliases": [alias, {"name": "Unseen", "url": SITE + "unseen"}]}, LINKS + [alias]
    )
    assert food["meta"]["discovery"]["restaurant"]["aliases"] == [alias]
    place = {"title": alias["name"], "detail": "10 Wharf Street, York", "url": SITE}
    assert restaurants.same_place(food, place)
    assert not restaurants.same_place(food, place | {"detail": "10 Wharf Street, Oxford"})
    assert not restaurants.same_place(food, place | {"title": "Unseen"})
    club = guides.FORMATS["activity"].article(
        {
            "name": "Drawing Club",
            "url": SITE,
            "about": "Outdoor sketching.",
            "place": place,
            "firstTime": [{"title": "Folding chair", "detail": "Bring one.", "url": SITE}],
            "connections": [place | {"detail": "Meet by the bakery door."}],
        },
        LINKS,
    )
    db = Store(tmp_path)
    db.put([club, food])
    for r in discoveries.shelf(db)["items"]:
        link = r["meta"]["discovery"]["relatedProfiles"][0]
        assert link["id"] != r["id"] and link["context"] == "Meet by the bakery door."
        assert "relatedProfiles" not in db.get(r["id"])["meta"]["discovery"]
    assert discoveries.respond(db, food["id"], "hidden")
    assert all(
        not r["meta"]["discovery"].get("relatedProfiles") for r in discoveries.shelf(db)["items"]
    )


async def test_responsive_listing_gallery_requires_observed_page_name_and_pixels(monkeypatch):
    page = SITE + "photos"
    photos = [
        {"name": "Birch Bakery", "url": page},
        {"name": "Birch Bakery", "url": SITE + "unseen"},
    ]
    data = DATA | {"branches": [BRANCH | {"illustratedPages": photos}]}
    heading = "Birch Bakery"

    async def fetch(url, *, image):
        if image:
            assert url in [SITE + "food.jpg", SITE + "blank.jpg"]
            return (600, 800) if url.endswith("food.jpg") else None
        assert url in (SITE, page)
        if url == SITE:
            return None
        return f"""<h1>{heading}</h1><img width="0" height="0" alt="Restaurant image" src="food.jpg">
        <img width="0" height="0" alt="Restaurant image" src="blank.jpg">
        <img width="1" height="1" alt="ad" src="other.png">""".encode()

    monkeypatch.setattr(restaurants.art, "fetch", fetch)
    links = [*LINKS, {"url": page}]
    for heading in ("Other Bakery", "Birch Bakery"):
        row = restaurants.article(data, links)
        await restaurants.finish(row, data, links)
        images = row["meta"]["discovery"]["images"]
        assert [p["url"] for p in images] == (
            [SITE + "food.jpg"] if heading == "Birch Bakery" else []
        )
        if images:
            assert images[0]["source"] == page


async def test_corrected_article_reuses_id_and_repeated_mail_without_web(tmp_path, fake_model):
    from parallax import discovery_context as ctx

    db = Store(tmp_path)
    save_settings(tmp_path, {"complete": True, "background": True})
    food = restaurants.article(DATA | {"aliases": [{"name": "Pain doré", "url": SITE}]}, LINKS)
    key = ctx.topic_key("venue", "Birch Bakery, York")
    original = food | {
        "id": key,
        "meta": food["meta"]
        | {
            "topic": "Birch Bakery, York",
            "category": "venue",
            "discovery": {
                "venue": {},
                "references": [],
                "images": [],
                "origins": ["first"],
                "followUps": [],
            },
        },
    }
    db.put([original])
    discoveries.respond(db, key, "saved")
    discoveries.respond(db, key, "love")
    discoveries.respond(db, key, "read")
    assert discoveries.backfill(db, original, food, "restaurant")
    assert discoveries.shelf(db)["items"][0]["meta"]["category"] == "restaurant"
    assert ctx.topic_category(db.get(key)) == "restaurant"
    assert db.get(identifier("saved", key))["meta"]["category"] == "restaurant"
    msg = {
        "id": "next",
        "kind": "mail",
        "title": "Meet at Pain dore",
        "date": stamp(),
        "source": "Example",
        "body": "Meet at Pain dore",
        "meta": {},
    }
    db.put([msg])

    async def runner(mode, query, payload, **opts):
        assert mode == "studio" and not opts["search"]
        assert "meeting point" in opts["instructions"] and "coffee houses" in opts["instructions"]
        yield {
            "type": "delta",
            "text": json.dumps(
                [
                    {
                        "item": 1,
                        "category": "restaurant",
                        "subject": "Pain dore",
                        "public": True,
                        "why": "A meeting point.",
                    }
                ]
            ),
        }

    fake_model(runner)
    await consider(tmp_path, db, {"new": [msg]})
    assert len(discoveries.shelf(db)["items"]) == 1
    m = db.get(key)["meta"]
    assert m["discovery"]["origins"] == ["first", "next"] and m["loved"] and m["reading"] == "read"


@pytest.mark.parametrize(
    ("food", "address", "kind"),
    [
        (False, BRANCH["address"], "venue"),
        (True, BRANCH["address"], "restaurant"),
        (True, "1 Other St, Bath", "venue"),
    ],
)
async def test_only_confirmed_contradiction_reopens_research(
    tmp_path, monkeypatch, food, address, kind, fake_model
):
    from parallax import guides

    turns = []

    async def fake(mode, topic, payload, **opts):
        turns.append(payload)
        info = {
            "name": "Birch Bakery",
            "url": SITE,
            "about": "Baking by the river.",
            "foodBusiness": food,
            "place": {"title": "Birch Bakery", "detail": address, "url": SITE},
            "visit": [{"title": "Visit", "detail": "Walk from the bridge.", "url": SITE}],
        }
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        yield {
            "type": "delta",
            "text": json.dumps({"venue": info} if len(turns) == 1 else {"restaurant": DATA}),
        }

    fake_model(fake)

    async def no_photos(*args, **kwargs):
        return None

    monkeypatch.setattr(restaurants.art, "fetch", no_photos)
    row = await guides.research(Store(tmp_path), "Birch Bakery", "venue")
    assert row["meta"]["category"] == kind
    assert len(turns) == (2 if food else 1)


def test_incomplete_extras_do_not_cost_a_checked_branch():
    branch = BRANCH | {
        "dishes": [{"name": "Soup"}, None, *BRANCH["dishes"]],
        "hours": [{"days": "Sunday"}, *BRANCH["hours"]],
        "ratings": None,
        "note": [],
        "gaps": [None],
    }
    data = DATA | {"url": "https://unconfirmed.example.org/", "branches": [branch]}
    row = restaurants.article(data, LINKS)
    checked = row["meta"]["discovery"]["restaurant"]["branches"][0]
    assert row["meta"]["link"] == SITE
    assert checked["dishes"] == BRANCH["dishes"] and checked["hours"] == BRANCH["hours"]
    with pytest.raises(ValueError):
        restaurants.article(data, [{"url": data["url"]}])
