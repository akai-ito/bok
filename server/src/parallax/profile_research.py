"""Research a business or a technology from its public name, never the owner's context."""

import json
import re
from datetime import UTC, date, datetime

from parallax import discovery_art as art
from parallax.prompts import discoveries as prompts
from parallax.screen_research import Evidence, objects, text


def public_subject(topic: str, previous=None) -> dict:
    inputs = {"date": datetime.now(UTC).date().isoformat(), "subject": topic}
    if previous:
        meta = previous["meta"]
        pages = [meta["link"], *(v["url"] for v in meta["discovery"]["references"][:4])]
        inputs["publicLeads"] = [link for p in pages if (link := art._link(p))]
    return inputs


def number(value):
    if isinstance(value, (float, int)) and not isinstance(value, bool) and abs(value) < 1e14:
        return value
    return None


def financials(raw, evidence):
    """Keep amounts in reported units. Compute shares only for complete, additive tables."""
    if not isinstance(raw, dict):
        return
    period = text(raw.get("period"), 90)
    currency = text(raw.get("currency"), 3).upper()
    unit = text(raw.get("unit")).lower()
    total = number(raw.get("revenue"))
    url = evidence.cite(raw.get("url"), period + " results", "Reported financial results")
    if not (
        url
        and period
        and re.fullmatch("[A-Z]{3}", currency)
        and unit in ("million", "billion")
        and total
        and total > 0
    ):
        evidence.gaps.append("Comparable reported revenue for this business")
        return
    result = {"period": period, "currency": currency, "unit": unit, "url": url, "revenue": total}
    income = number(raw.get("netIncome"))
    if income is not None:
        result["netIncome"] = income
    prior = number(raw.get("priorRevenue"))
    if prior and prior > 0:
        result["growth"] = round(100 * (total - prior) / prior, 1)
    segments = objects(raw.get("segments"))
    names = [text(x.get("title"), 95) for x in segments]
    revenues = [number(x.get("revenue")) for x in segments]

    def reconciles(values, amount):
        return (
            amount
            and 0 < amount <= total
            and all(v is not None and 0 <= v <= amount for v in values)
            and abs(sum(values) - amount) <= amount * 0.002
        )

    if not segments:
        return result
    if (
        not 2 <= len(names) <= 12
        or not all(names)
        or len(set(names)) != len(names)
        or not reconciles(revenues, total)
    ):
        evidence.gaps.append("A complete revenue breakdown that matches the reported total")
        return result
    rows = result["segments"] = [
        {"title": name, "revenue": value} for name, value in zip(names, revenues, strict=True)
    ]
    gross = number(raw.get("grossProfit"))
    profits = []
    for record, sale in zip(segments, revenues, strict=True):
        margin = number(record.get("grossProfit"))
        cost = number(record.get("cost"))
        if margin is None and cost is not None and cost >= 0:
            margin = sale - cost
        profits.append(margin if margin is not None and margin <= sale else None)
    if reconciles(profits, gross):
        result["grossProfit"] = gross
        for row, profit in zip(rows, profits, strict=True):
            row["grossProfit"] = profit
    elif gross is not None and any(p is not None for p in profits):
        evidence.gaps.append("A comparable gross profit split for every segment")
    return result


def entry(raw, evidence, group):
    if not isinstance(raw, dict):
        return
    title = text(raw.get("title"), 150)
    detail = text(raw.get("detail"), 670)
    if not title or not detail:
        return
    if not (url := evidence.cite(raw.get("url"), title, title + " · Source unconfirmed")):
        return
    result = {"title": title, "detail": detail, "url": url}
    if group == "news":
        try:
            published = date.fromisoformat(str(raw.get("date")))
        except ValueError:
            return
        status = text(raw.get("status")).lower()
        if (
            status not in ("planned", "shipped", "announced")
            or published > datetime.now(UTC).date()
        ):
            return
        result.update(status=status, date=published.isoformat())
    if group == "connections":
        if raw.get("kind") not in ("company", "technology"):
            return
        result["kind"] = raw["kind"]
    if group == "samples":
        audio = art._link(raw.get("audio"))
        if not audio or not audio.lower().endswith((".wav", ".mp3")):
            return
        result["audio"] = audio
    return result


class ProfileEvidence(Evidence):
    """A heading or PDF page is part of the document we opened. Keep the deep link."""

    @staticmethod
    def document(raw):
        if not isinstance(raw, str):
            return None
        return re.sub(r"#(?:[a-zA-Z0-9_.:-]{1,100}|page=[0-9]{1,4})$", "", raw)

    def cite(self, raw, title, gap=None):
        from parallax.discovery_context import checked_link

        url = checked_link(raw) if isinstance(raw, str) else None
        if url and any(self.document(link) == self.document(url) for link in self.seen):
            self.seen.add(url)
        return super().cite(raw, title, gap)


def profile(kind, data, links, groups, singles):
    evidence = ProfileEvidence(links)
    fields = {"label": text(data.get("label"), 145)}
    for group in (*groups, "connections"):
        items = fields[group] = []
        seen = set()
        for candidate in objects(data.get(group))[:12]:
            if obj := entry(candidate, evidence, group):
                key = obj.get("audio", obj["title"].casefold())
                if key not in seen:
                    seen.add(key)
                    items.append(obj)
    for key in (*singles, "finding"):
        if value := entry(data.get(key), evidence, key):
            fields[key] = value
    if kind == "company":
        fields["news"].sort(key=lambda x: x["date"], reverse=True)
        fields["finance"] = financials(data.get("finance"), evidence)
    else:
        fields["edition"] = text(data.get("edition"), 145)
    row = evidence.article(kind, data, fields)
    row["meta"]["hook"] = fields["label"] or row["body"].split(". ")[0][:115]
    return row


class Company:
    CATEGORY = "company"

    @staticmethod
    def article(data, links):
        return profile(
            "company", data, links, ("products", "people", "work", "news", "business"), ("listing",)
        )


class Technology:
    CATEGORY = "technology"

    @staticmethod
    def article(data, links):
        return profile(
            "technology",
            data,
            links,
            ("examples", "samples", "steps", "options", "alternatives"),
            ("maker", "demo"),
        )


FORMATS = {m.CATEGORY: m for m in (Company, Technology)}


async def research(db, topic, kind, *, previous=None, focus: str = ""):
    from parallax import profile_media, screen_research
    from parallax.discoveries import generate

    def parse(raw, links):
        if raw in ("null", "NONE"):
            return
        value = json.loads(raw).get(kind) if raw.startswith("{") else None
        if not isinstance(value, dict):
            raise TypeError("Missing profile")
        return value, links

    prompt = prompts.profile(FORMATS[kind].CATEGORY, public_subject(topic, previous), focus=focus)
    result = await generate(db, topic, prompt, parse)
    if result:
        row = await screen_research.verify(db, FORMATS[kind], *result)
        return await profile_media.illustrate(row, previous)


def connect(items):
    """Join explicit, cited relationships only on the full private response.

    No shelf goes to public research. No foreign IDs are persisted in the article
    or its bookmarks. A new, hidden or removed discovery changes the next response.
    """
    profiles = {}
    keys = {}
    for row in items:
        meta = row["meta"]
        kind = meta.get("category")
        details = meta.get("discovery") or {}
        details.pop("relatedProfiles", None)
        if (
            kind not in FORMATS
            or not details.get(kind)
            or meta.get("restricted")
            or meta.get("reading") == "hidden"
            or meta.get("state") == "dismissed"
        ):
            continue
        key = row["id"]
        profiles[key] = details[kind]
        for name in [row["title"], meta.get("topic")]:
            if name:
                keys.setdefault((kind, art._words(name)), set()).add(key)

    titles = {r["id"]: r["title"] for r in items if r["id"] in profiles}
    relations = {key: {} for key in profiles}

    def pair(key, target, record, role, inverse):
        if target == key:
            return
        for src, dst, tag in ((key, target, role), (target, key, inverse)):
            if dst not in relations[src] or tag in ("maker", "product"):
                relations[src][dst] = {
                    "id": dst,
                    "role": tag,
                    "url": record["url"],
                    "context": record["title"],
                }

    def link(key, record, kind, role, inverse):
        if not record or not record.get("url"):
            return
        ids = keys.get((kind, art._words(record["title"])), set())
        if len(ids) == 1:
            pair(key, next(iter(ids)), record, role, inverse)

    for key, info in profiles.items():
        link(key, info.get("maker"), "company", "maker", "product")
        for record in info.get("products", []):
            link(key, record, "technology", "product", "maker")
        for record in info.get("alternatives", []):
            link(key, record, "technology", "alternative", "alternative")
        for record in info["connections"]:
            link(key, record, record["kind"], "connection", "connection")

    # A named example in a cited passage is a mention, not proof of ownership.
    # Match the complete published title, never substrings or a loose alias.
    mentions = {}
    for (_, alias), ids in keys.items():
        mentions.setdefault(alias, set()).update(ids)
    for target, title in titles.items():
        if len(title) < 5 or len(mentions[art._words(title)]) != 1:
            continue
        pattern = re.compile(r"(?<![\w-])" + re.escape(title) + r"(?![\w-])")
        for key, info in profiles.items():
            if key == target or target in relations[key]:
                continue
            entries = [info.get("finding")]
            for field in ("news", "business", "examples", "options", "work", "steps"):
                entries.extend(info.get(field, []))
            for entry in entries:
                if entry and pattern.search(entry["title"] + " " + entry["detail"]):
                    pair(key, target, entry, "mentions", "mentionedBy")
                    break

    for row in items:
        if row["id"] in profiles:
            details = row["meta"]["discovery"]
            details["relatedProfiles"] = list(relations[row["id"]].values())
