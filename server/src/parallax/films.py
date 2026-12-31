"""Single films, TV series and film collections."""

from .screen_research import Evidence, lines, objects, text

CATEGORY = "film"

GUIDE = """
Return {"film":{...}}. Identify the exact film, TV series or whole film series. Check
official studio/distributor or broadcaster pages, credits, a real trailer and UK
listings. Be careful with adaptations, remakes and year. Fields inside film:
name (short title without year), kind (movie, series or collection), year (release
year or range as a string), genre (one or two), duration (e.g. 1h 32m or season 1
episode count and usual length), certificate (UK age rating if verified),
url (primary official page), publisher, about (55–85 words of natural jacket prose,
the premise, tone and one telling detail without spoilers), credits (a string such
as Directed by ... or Created by ...), cast (array of 2–4 lead names), creditsUrl
(evidence for credits and facts), artUrl (official illustrated title page with
a poster or still), trailer (link official studio trailer page or official
YouTube trailer with exact title and channel established by search, no playback needed, for a series prefer the first instalment, avoid spoilers),
ratings (up to two {title,score,url} e.g. IMDb or critics' aggregate, name the
scale, cite the exact rating page, never estimate or apply part scores to whole),
watch (up to three {title,offer,url}, title=service e.g. Apple TV, offer=specific
access e.g. subscription, rental or which seasons. Check UK only, prefer official
watch pages or JustWatch UK for the exact title, no affiliate or sign-in links.
For a collection specify which films. Do not assume all are on the same service),
start (one short practical sentence on where to start or whether prior viewing
matters, explain why), order (for a collection list all main films in viewing order,
for TV list released seasons only, array of {title,year (string),duration (or episode
count),url}. Confirm order on a reliable guide. No plot summaries of later entries),
related (2–3 specific {title,connection,url}, one sentence explaining what is similar
and what changes, verify each work on its own page), followUps (two good questions),
gaps (array of concise useful uncertainties). Skip unsupported fields. Batch related
lookups, limit to roughly 12 searches or opens, return promptly.
"""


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
