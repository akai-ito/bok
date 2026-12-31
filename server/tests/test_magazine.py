from copy import deepcopy
from datetime import date

from parallax.magazine import opening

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
