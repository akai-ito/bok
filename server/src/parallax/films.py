"""Single films, TV series and film collections."""

from .screen_research import Evidence, lines, objects, text

CATEGORY = "film"


def article(data, links):
    evidence = Evidence(links)
    kind = data.get("kind")
    if kind not in ("movie", "collection", "series"):
        raise ValueError("Unknown film format")
    credits = evidence.cite(data.get("creditsUrl"), "Credits and details", "Full credits")
    fields = {
        "kind": kind,
        "year": text(data.get("year"), 38),
        "genre": text(data.get("genre"), 90) or ", ".join(lines(data.get("genre"), 60)[:2]),
        "duration": text(data.get("duration"), 130),
        "certificate": text(data.get("certificate"), 45),
        "start": text(data.get("start"), 420),
        "credits": "",
        "cast": [],
        "trailer": evidence.cite(data.get("trailer"), "Official trailer", "Official trailer"),
        "artUrl": evidence.cite(data.get("artUrl"), "Artwork"),
    }
    if credits or not data.get("creditsUrl"):
        fields.update(credits=text(data.get("credits"), 350), cast=lines(data.get("cast"), 110)[:5])
    for key, attr, count in [
        ("ratings", "score", 2),
        ("watch", "offer", 4),
        ("order", "year", 20),
        ("related", "connection", 3),
    ]:
        rows = fields[key] = []
        seen = set()
        for row in objects(data.get(key)):
            name = text(row.get("title"), 175)
            value = text(row.get(attr), 480 if key == "related" else 155)
            if not name or name.casefold() in seen or (not value and key != "order"):
                continue
            url = evidence.cite(row.get("url"), name, name + " · Source unconfirmed")
            if url:
                item = {"title": name, attr: value, "url": url}
                if key == "order":
                    item["duration"] = text(row.get("duration"), 100)
                rows.append(item)
                seen.add(name.casefold())
            if len(rows) >= count:
                break
    if len(fields["order"]) < len(objects(data.get("order"))):
        # Never number a partial list as if the first surviving title were the start.
        fields["order"] = []
        evidence.gaps.insert(0, "Complete viewing order")
    return evidence.article(CATEGORY, data, fields)
