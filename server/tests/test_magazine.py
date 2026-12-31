from copy import deepcopy
from datetime import date

import httpx
import pytest

from parallax.magazine import assess, opening
from parallax.models import RejectedResponse, studio
from parallax.store import Store

TODAY = date(2026, 1, 1)


def article(key, kind, count=1, **meta):
    art = [
        {"source": "https://example.org", "url": f"https://example.org/{n}"} for n in range(count)
    ]
    return {
        "id": key,
        "meta": {
            "category": kind,
            "discovery": {kind: {"checked": "2025-12-29"}, "images": art},
            **meta,
        },
    }


def test_opening_cites_pairs_and_leaves_source_order_alone():
    venue = article("hall", "venue")
    venue["meta"]["discovery"]["relatedProfiles"] = [
        {"role": "mentions", "id": "recital", "url": "https://example.org/show"}
    ]
    rows = [
        article("logo", "company", priority=2),
        article("gallery", "travel", 3),
        venue,
        article("column", "essay", 0),
        article("recital", "event"),
    ]
    before = deepcopy(rows)
    assert opening(rows, TODAY) == [["gallery"], ["hall", "recital"], ["column"]]
    assert rows == before
    venue["meta"]["discovery"]["relatedProfiles"] = []
    assert all(len(row) == 1 for row in opening(rows, TODAY))


def test_no_ineligible_or_invented_opening():
    rows = [
        article("one", "restaurant", 5, reading="read"),
        article("two", "restaurant", 5, reading="later"),
        article("three", "film", 5, reading="hidden"),
        article("four", "film", 5, blocked=True),
        article("five", "travel", restricted=True),
        article("six", "essay", 0),
        article("seven", "festival"),
    ]
    rows[-1]["meta"]["discovery"]["festival"]["edition"] = {"start": "2025-12-31"}
    assert not opening(rows, TODAY)
    assert opening(rows + [article("eight", "book")], TODAY) == [["eight"], ["six"]]


def test_studio_boosts_are_bounded_and_never_carry_over(tmp_path):
    import json

    from parallax.magazine import interest

    rows = [
        {**article("one", "restaurant", 3), "date": "old"},
        {**article("two", "travel", 3), "date": "latest"},
    ]
    assert opening(rows, TODAY)[0] == ["one"]
    cache = tmp_path / "magazine.json"
    cache.write_text(
        json.dumps(
            {
                "day": TODAY.isoformat(),
                "articles": {
                    "one": ["old", 23],
                    "two": ["latest", 9],
                },
            }
        )
    )
    boost = interest(tmp_path, rows, TODAY)
    assert boost == {"two": 9}
    assert opening(rows, TODAY, boost)[0] == ["two"]
    assert interest(tmp_path, rows, date(2026, 1, 2)) == {}
    rows[1]["date"] = "new"
    assert interest(tmp_path, rows, TODAY) == {}
    cache.write_text("incomplete")
    assert interest(tmp_path, rows, TODAY) == {}


async def test_editorial_decider_preserves_keyed_probabilities(tmp_path, monkeypatch):
    db = Store(tmp_path)
    batch = [
        {"id": "one", "title": "A map", "meta": {}},
        {"id": "two", "title": "A book", "meta": {}},
    ]
    scores = {"s1": {"probabilities": {"timely": 0.9}}, "s0": {"probabilities": {"timely": 0.1}}}

    async def post(client, url, *, json):
        assert url == "http://studio.invalid/v1/systemone"
        assert set(json["questions"]) == {"s0", "s1"}
        assert json["questions"]["s0"]["type"] == "choice"
        assert set(json["questions"]["s1"]["criteria"]) == {"general", "timely"}
        return httpx.Response(
            200,
            request=httpx.Request("POST", url),
            json={"answers": scores, "usage": {"input_tokens": 1, "output_tokens": 1}},
        )

    monkeypatch.setattr(studio, "STUDIO", "http://studio.invalid")
    monkeypatch.setattr(httpx.AsyncClient, "post", post)
    assert await assess(tmp_path, db, batch) == {"one": 1, "two": 8}
    scores["s0"]["probabilities"]["timely"] = 1.01
    with pytest.raises(RejectedResponse):
        await assess(tmp_path, db, batch)
