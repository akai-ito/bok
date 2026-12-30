from datetime import UTC, date, datetime, timedelta

from parallax import discoveries, editions
from parallax.discovery_context import topic_key
from parallax.store import Store


def story(name, category="book", *, days=0, priority=1, state="unread", origin="source"):
    return {
        "id": topic_key(category, name),
        "kind": "discovery",
        "source": "Museum",
        "title": name,
        "body": "The museum published its collection of pencil studies for visitors to compare.",
        "date": (datetime.now(UTC) - timedelta(days=days)).isoformat(),
        "meta": {
            "priority": priority,
            "topic": name,
            "reading": state,
            "link": "https://example.org/",
            "state": "new",
            "discovery": {"origins": [origin], "images": [], "references": [], "followUps": []},
        },
    }


def test_reading_a_lead_only_recomposes_that_section(tmp_path):
    db = Store(tmp_path)
    lead = story("The valley", "travel", priority=2)
    db.put(
        [lead, story("East", "travel"), story("West", "travel"), story("Plates"), story("Drawing")]
    )
    page = editions.edition(db)
    assert len([x for x in page["items"] if x["meta"]["edition"].get("pair")]) == 1
    assert page["sections"][0]["ids"][0] == lead["id"]
    assert "edition" not in db.get(lead["id"])["meta"]
    assert discoveries.respond(db, lead["id"], "read")
    after = editions.edition(db)
    assert after["sections"][1] == page["sections"][1]
    assert after["sections"][0]["ids"][0] != lead["id"]
    assert discoveries.respond(db, lead["id"], "unread")
    assert editions.edition(db) == page


def test_tomorrow_ten_arrivals_can_change_the_opening(tmp_path):
    db = Store(tmp_path)
    db.put([story("Old", "travel", days=1), story("A reference", "company", days=1)])
    assert editions.edition(db)["sections"][0]["key"] == "travel"
    db.put([story(str(i), "company", priority=0) for i in range(9)])
    assert editions.edition(db)["sections"][0]["key"] == "travel"
    db.put([story("Closing", "festival", priority=2)])
    page = editions.edition(db)
    assert [s["key"] for s in page["sections"]] == ["festival", "travel", "company"]
    ids = [key for s in page["sections"] for key in s["ids"]]
    assert len(set(ids)) == len(ids) == 12


def test_year_of_reading_has_no_overlaps_and_no_missing_days(tmp_path):
    db = Store(tmp_path)
    db.put(
        [
            story(f"{i}-{j}", days=i, state="read" if j < 3 else "unread")
            for i in range(365)
            for j in range(10)
        ]
    )
    page = editions.edition(db)
    assert len(page["items"]) == 70
    assert sum(p["counts"]["unread"] for p in page["periods"]) == 2555
    ids = []
    for p in page["periods"]:
        issue = editions.edition(db, date.fromisoformat(p["id"]))
        assert len(issue["items"]) <= 70
        ids.extend(x["id"] for x in issue["items"])
    assert len(ids) == len(set(ids)) == 3650


def test_supplements_match_the_source_and_never_leak_local_paths(tmp_path):
    import json

    db = Store(tmp_path)
    item = story("Sketch")
    db.put([item])
    root = tmp_path / "discovery-editions"
    root.mkdir()
    (root / "features.json").write_text(
        json.dumps(
            {
                item["id"]: {
                    "link": "https://example.org/",
                    "photos": [{"file": "../private.jpg"}],
                    "headline": "One line",
                }
            }
        )
    )
    assert editions.photograph(db, item["id"], 0) is None
    assert editions.photograph(db, item["id"], -1) is None
    page = editions.edition(db)
    assert "private.jpg" not in json.dumps(page)
    assert page["items"][0]["meta"]["edition"]["headline"] == "One line"


def test_arrival_preserves_comparison_until_read_or_source_changes(tmp_path):
    import json

    db = Store(tmp_path)
    one, two = story("Exhibit", "venue"), story("Illustrations")
    db.put([one, two])
    root = tmp_path / "discovery-editions"
    root.mkdir()
    comparison = {
        "asOf": two["date"],
        "question": "How is a study different from a finished drawing?",
        "parts": [{"id": x["id"], "date": x["date"], "quote": x["body"]} for x in (one, two)],
    }
    (root / "features.json").write_text(json.dumps({"comparison": comparison}))
    old = editions.edition(db)["connection"]
    assert old
    db.put([story("Unrelated", "company", priority=0)])
    assert editions.edition(db)["connection"] == old
    for state in ("read", "hidden", "later"):
        discoveries.respond(db, one["id"], state)
        assert editions.edition(db)["connection"] is None
    discoveries.respond(db, one["id"], "unread")
    assert editions.edition(db)["connection"] == old
    two["body"] = "The page changed."
    db.put([two])
    assert not editions.edition(db)["connection"]
