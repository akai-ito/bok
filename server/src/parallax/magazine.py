"""Choose a small opening over the private, newest-first shelf. Never change the shelf."""

from datetime import date


def _art_count(details, category):
    record = details.get(category) or {}
    pictures = list(details.get("images") or [])
    if category == "restaurant":
        branches = record.get("branches") or []
        branch = next((b for b in branches if b.get("id") == record.get("preferred")), None)
        if branch or branches:
            pictures.extend((branch or branches[0]).get("photos") or [])
    elif category == "travel":
        for trip in record.get("experiences") or []:
            pictures.extend(trip.get("photos") or [])
            pictures.extend(stop.get("photo") for stop in trip.get("stops") or [])
    elif category == "festival":
        picks = (record.get("programme") or {}).get("picks") or []
        pictures.extend(p.get("art") for p in picks)
    return len({p["url"] for p in pictures if p and p.get("source") and p.get("url")})


def opening(items, today: date) -> list[list[str]]:
    """Prefer recent visual subjects, a real connection, then a change of pace.

    Scores describe the suitability of the layout, never eligibility for the feed.
    The phone keeps this sequence until the reader asks to see new arrivals.
    """
    candidates = {}
    for item in items:
        meta = item["meta"]
        if (
            meta.get("blocked")
            or meta.get("restricted")
            or meta.get("state") == "dismissed"
            or meta.get("reading", "unread") != "unread"
        ):
            continue
        category = meta.get("category")
        details = meta.get("discovery") or {}
        if not category or not details.get(category):
            continue
        info = details[category]
        sessions = (info.get("sections") or {}).get("sessions") or []
        dates = [s["date"] for s in sessions if s.get("date")]
        if category == "festival":
            edition = info.get("edition") or {}
            if end := edition.get("end") or edition.get("start"):
                dates.append(end)
        if dates and max(dates) < today.isoformat():
            continue
        recent = max(0, 14 - len(candidates))
        score = recent + 2 * (meta.get("priority") or 0) + 3 * bool(meta.get("updates"))
        art = _art_count(details, category)
        candidates[item["id"]] = (category, score, art, details.get("relatedProfiles") or [])

    covers = {}
    for key, (kind, score, art, _) in candidates.items():
        if art and kind not in {"essay", "service"}:
            visual = kind in {"travel", "restaurant", "film", "book", "venue", "festival"}
            covers[key] = score + 4 * min(art, 3) + 5 * visual
    if not covers:
        return []
    lead = max(covers, key=covers.get)
    rows = [[lead]]
    used = {lead}
    pairs = {}
    for key, (kind, score, art, links) in candidates.items():
        if key in used or not art:
            continue
        for link in links:
            other = link["id"]
            if other in used or other == key or other not in candidates or not link.get("url"):
                continue
            second, value, photos, _ = candidates[other]
            if not photos:
                continue
            specific = link["role"] in {"maker", "product", "alternative"} or (
                kind in {"venue", "restaurant"} and second in {"event", "activity", "workshop"}
            )
            if specific or link["role"] == "connection":
                pairs[key, other] = score + value + 5 * specific
    if pairs:
        pair = max(pairs, key=pairs.get)
        rows.append(list(pair))
        used.update(pair)

    seen = {candidates[key][0] for key in used}
    while len(used) < (4 if pairs else 3):
        alternatives = {
            key: score + 9 * (kind == "essay")
            for key, (kind, score, art, _) in candidates.items()
            if kind not in seen
        }
        if not alternatives:
            break
        key = max(alternatives, key=alternatives.get)
        rows.append([key])
        used.add(key)
        seen.add(candidates[key][0])
    return rows
