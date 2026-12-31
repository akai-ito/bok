import json

import pytest
from fastapi.testclient import TestClient

from parallax import discoveries, discovery_media, guides
from parallax.api import make_app
from parallax.store import Store

PAGE = "https://paper.example.org/meeting"
OBSERVED = [{"url": PAGE}]
POINT = {"title": "Fold", "detail": "Try a double fold.", "url": PAGE}


def data(kind, title="Paper club"):
    return {
        "name": title,
        "about": "A club outing to make paper models.",
        "url": PAGE,
        guides.SECTIONS[kind][1]: [POINT],
    }


@pytest.mark.parametrize("kind", guides.GUIDES)
async def test_requested_guide_uses_its_own_prompt(tmp_path, monkeypatch, kind):
    async def inspect(*args):
        return None

    monkeypatch.setattr(discovery_media, "inspect", inspect)
    prompts = []

    async def fake(mode, topic, prompt, **options):
        prompts.append(prompt)
        assert mode == "codex" and options["search"]
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": OBSERVED}
        yield {
            "type": "delta",
            "text": json.dumps({"research": kind} if len(prompts) == 1 else {kind: data(kind)}),
        }

    db = Store(tmp_path)
    row = await discoveries.research(db, "A paper club", fake)
    assert row["meta"]["category"] == kind and guides.GUIDES[kind] in prompts[1]
    assert all(t not in prompts[1] for k, t in guides.GUIDES.items() if k != kind)
    assert row["meta"]["discovery"][kind]["sections"][guides.SECTIONS[kind][1]] == [POINT]


def test_dates_and_sources():
    raw = data("event")
    raw.update(
        sessions=[
            dict(POINT, date=d, time="25:90")
            for d in ("2020-01-02", "bad", "2999-02-30", "2999-04-01")
        ],
        place=dict(POINT, url="https://invented.example.org/"),
        action=dict(POINT, url="http://localhost/"),
    )
    event = guides.FORMATS["event"].article(raw, OBSERVED)["meta"]["discovery"]["event"]
    assert event["sections"]["sessions"] == [dict(POINT, date="2999-04-01")]
    assert not event["action"] and not event["place"] and event["gaps"]
    with pytest.raises(ValueError):
        guides.FORMATS["event"].article(raw, [])


def test_connections_private_and_bidirectional(tmp_path):
    db = Store(tmp_path)
    venue = guides.FORMATS["venue"].article(data("venue", "Paper hall"), OBSERVED)
    club = guides.FORMATS["activity"].article(
        dict(data("activity"), connections=[dict(POINT, title="Paper hall")]), OBSERVED
    )
    db.put([venue, club])
    for row in discoveries.shelf(db)["items"]:
        link = row["meta"]["discovery"]["relatedProfiles"][0]
        assert link["id"] != row["id"] and link["url"] == PAGE
        assert "relatedProfiles" not in db.get(row["id"])["meta"]["discovery"]
    discoveries.respond(db, venue["id"], "hidden")
    assert all(
        not r["meta"]["discovery"].get("relatedProfiles") for r in discoveries.shelf(db)["items"]
    )


def test_research_focus_is_ephemeral(tmp_path, monkeypatch):
    prompts = []

    async def inspect(*args):
        return None

    monkeypatch.setattr(discovery_media, "inspect", inspect)

    async def fake(mode, topic, prompt, **options):
        prompts.append(prompt)
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": OBSERVED}
        raw = dict(data("activity"), place=dict(POINT, url=PAGE + "/unknown"))
        yield {"type": "delta", "text": json.dumps({"activity": raw} if len(prompts) == 1 else [])}

    token = "x" * 40
    app = make_app(tmp_path, token, runner=fake)
    db = app.state.store
    row = guides.FORMATS["activity"].article(data("activity"), OBSERVED)
    row["meta"].update(why="Private reason", topic="Private query", loved=True, reading="read")
    db.put([row])
    endpoint = "/v1/discoveries/" + row["id"] + "/research?scope=article"
    focus = "Which materials are supplied?"
    with TestClient(app, headers={"Authorization": "Bearer " + token}) as client:
        assert client.post(endpoint, json={"focus": "x" * 401}).status_code == 422
        assert client.post(endpoint, json={"focus": focus}).json() == {"found": True}
    assert len(prompts) == 2 and focus in prompts[0] and focus not in prompts[1]
    assert "Private reason" not in str(prompts) and "Private query" not in str(prompts)
    updated = db.get(row["id"])
    assert (
        focus not in str(updated)
        and updated["meta"]["loved"]
        and updated["meta"]["reading"] == "read"
    )
