"""Plan a week of reading. Reading the plan never edits a record or runs a model."""

import json
from collections import Counter, defaultdict
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

from .discoveries import feed_item

# A familiar running order. Only the section with the strongest opening moves.
SECTIONS = {
    "travel": "Travel",
    "festival": "Festivals",
    "book": "Books",
    "venue": "Venues",
    "restaurant": "Restaurants",
    "technology": "Technology",
    "workshop": "Workshops",
    "film": "Films",
    "company": "Companies",
    "service": "Services",
    "activity": "Activities",
    "essay": "Essays",
    "event": "Events",
    "other": "Further reading",
}
KEY = "discoveries.editor.v1"


def publication(db):
    # Authored supplements are private content, never code or changes to the source article.
    path = db.path.parent / "discovery-editions" / "features.json"
    return json.loads(path.read_text()) if path.is_file() else {}


def photograph(db, key, index):
    if not 0 <= index < 8:
        return None
    article = publication(db).get(key)
    if not article or index >= len(article.get("photos", [])):
        return None
    name = article["photos"][index]["file"]
    if Path(name).name != name or not name.endswith(".jpg"):
        return None
    path = db.path.parent / "discovery-editions" / name
    if not path.is_file() or path.is_symlink() or path.stat().st_size > 3_000_000:
        return None
    return path.read_bytes()


def issue_start(day, boundary):
    return boundary if day >= boundary else day - timedelta(days=day.weekday())


def kind(item):
    return item["meta"].get("category") or "other"


def reading(item):
    return item["meta"].get("reading", "unread")


def desk(db):
    with db.db() as conn:
        row = conn.execute("SELECT value FROM preferences WHERE key=?", (KEY,)).fetchone()
    return json.loads(row[0]) if row else {}


def score(item):
    meta = item["meta"]
    note = meta["edition"]
    # A sourced development on a choice beats a feature. Repetition is never a vote.
    if meta.get("updates"):
        return 9 if meta.get("state") == "saved" or meta.get("readOriginal") else 7
    if note.get("pick"):
        return 6
    if note.get("chapters") and note.get("photos"):
        return 5
    if meta.get("priority") == 2:
        return 4
    if note.get("photos") or note.get("headline"):
        return 3
    return 1 + int(meta.get("priority", 0))


def prepare(item, features, notes):
    meta = item["meta"]
    note = {}
    if (entry := features.get(item["id"])) and entry.get("link") == meta.get("link"):
        note = {k: v for k, v in entry.items() if k != "link"}
        if "photos" in note:
            note["photos"] = [{k: v for k, v in p.items() if k != "file"} for p in note["photos"]]
    pick = notes.get("pick")
    if (
        not meta.get("updates")
        and pick
        and pick["id"] == item["id"]
        and pick["date"] == item["date"]
    ):
        note["pick"] = pick["reason"]
    if not note.get("chapters") and (parts := meta.get("discovery", {}).get("chapters")):
        note["chapters"] = parts
    meta["edition"] = note


def treatment(item, lead):
    meta = item["meta"]
    note = meta["edition"]
    if meta.get("updates"):
        return "update"
    if note.get("photos"):
        return "photo"
    if note.get("event"):
        return "date"
    if lead and (score(item) >= 3 or kind(item) in ("book", "essay", "travel", "festival")):
        if kind(item) in ("travel", "venue", "activity", "restaurant", "film") and meta.get(
            "discovery", {}
        ).get("images"):
            return "photo"
        return "type"
    return "line"


def section(category, items):
    # Read, later and hidden are reachable through Contents but never affect the cover.
    live = [x for x in items if reading(x) == "unread"]
    best = max(live, key=score, default=None)
    ranked = sorted(
        items, key=lambda x: (x is not best, x["meta"]["edition"].get("event", "9999"), -score(x))
    )
    paired = set()
    for row in ranked:
        note = row["meta"]["edition"]
        note["style"] = treatment(row, row is best)
        if (
            category not in ("travel", "venue", "restaurant", "activity")
            or row is best
            or row["id"] in paired
            or reading(row) != "unread"
            or note["style"] == "update"
        ):
            continue
        origins = set(row["meta"].get("discovery", {}).get("origins", []))
        other = next(
            (
                x
                for x in ranked
                if x is not row
                and x is not best
                and reading(x) == "unread"
                and not x["meta"].get("updates")
                and x["id"] not in paired
                and origins.intersection(x["meta"].get("discovery", {}).get("origins", []))
            ),
            None,
        )
        if other:
            note["pair"] = other["id"]
            paired.update((row["id"], other["id"]))
    reason = ""
    if best:
        top = best["meta"]["edition"]
        reason = (
            top.get("reason")
            or top.get("pick")
            or {
                "update": "A dated development changes an earlier article. Read the change first.",
                "photo": "Start with the place itself. The photograph gives the rest of the story context.",
                "date": "The dates let you compare these events at a glance.",
                "type": "The central idea carries the opening. The details are one tap away.",
                "line": "A short introduction is enough to decide which subject to explore.",
            }[top["style"]]
        )
        if top["style"] == "update":
            reason = "A dated development changes an earlier article. Read the change first."
        if paired:
            reason += " Two subjects from the same exchange share a row."
    return {
        "key": category,
        "title": SECTIONS[category],
        "reason": reason,
        "ids": [x["id"] for x in ranked],
    }, score(best) if best else 0


def connection(db, items, notes, features):
    # A commissioned comparison is specific to the original batch. A later issue
    # can draw a second piece from an older week, without loading that whole week.
    feature = notes.get("connection")
    # Ordinary arrivals should not expire a commissioned comparison. Its evidence
    # is checked again below. A new accepted comparison can take its place.
    if (
        not feature
        and (manual := features.get("comparison"))
        and any(row["date"] == manual["asOf"] for row in items)
    ):
        feature = manual
    if not feature:
        return None
    index = {x["id"]: x for x in items if reading(x) == "unread"}
    if not any(part["id"] in index for part in feature["parts"]):
        return None
    parts = []
    for part in feature["parts"]:
        item = index.get(part["id"]) or db.get(part["id"])
        if (
            not item
            or item["kind"] != "discovery"
            or item["meta"].get("state") == "dismissed"
            or reading(item) != "unread"
            or item["meta"].get("restricted")
            or item["date"] != part["date"]
            or part["quote"] not in item["body"]
        ):
            return None
        parts.append({**part, "title": item["title"], "source": item["source"]})
    return {"question": feature["question"], "parts": parts}


def edition(db, period=None, *, today=None):
    today = today or datetime.now(UTC).date()
    boundary = today - timedelta(days=6)
    groups = defaultdict(Counter)
    with db.db() as conn:
        conn.execute("BEGIN")
        for day, state, count in conn.execute("""
            SELECT substr(date,1,10),coalesce(json_extract(meta,'$.reading'),'unread'),count(*)
            FROM records WHERE kind='discovery' AND json_extract(meta,'$.state') IS NOT 'dismissed'
            GROUP BY 1,2"""):
            groups[issue_start(date.fromisoformat(day), boundary)][state] += count
        dates = sorted(groups, reverse=True)
        start = period if period is not None else (dates[0] if dates else boundary)
        end = (
            today + timedelta(days=1)
            if start == boundary
            else min(start + timedelta(days=7), boundary)
        )
        rows = conn.execute(
            """
            SELECT * FROM records WHERE kind='discovery' AND date>=? AND date<?
            AND json_extract(meta,'$.state') IS NOT 'dismissed' ORDER BY date DESC,id""",
            (start.isoformat(), end.isoformat()),
        )
        items = [feed_item(db.unpack(r)) for r in rows]
    notes, features = desk(db), publication(db)
    grouped = defaultdict(list)
    for item in items:
        prepare(item, features, notes)
        grouped[kind(item)].append(item)
    sections = [section(k, grouped[k]) for k in SECTIONS if k in grouped]
    if sections:
        sections.insert(0, sections.pop(max(range(len(sections)), key=lambda i: sections[i][1])))
    return {
        "items": items,
        "period": start.isoformat(),
        "periods": [{"id": d.isoformat(), "counts": dict(groups[d])} for d in dates],
        "sections": [s for s, _ in sections],
        "connection": connection(db, items, notes, features) if period is None else None,
    }
