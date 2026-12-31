import json

import pytest
from fastapi.testclient import TestClient

from parallax import discoveries, discovery_media, guides
from parallax.api import make_app
from parallax.prompts import render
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


@pytest.mark.parametrize("kind", guides.FORMATS)
async def test_requested_guide_uses_its_own_prompt(tmp_path, monkeypatch, kind, fake_model):
    async def inspect(*args):
        return None

    monkeypatch.setattr(discovery_media, "inspect", inspect)
    prompts = []

    async def fake(mode, topic, payload, **options):
        prompts.append(options["instructions"])
        assert topic == "A paper club" and topic not in prompts[-1]
        assert topic in payload
        assert mode == "codex" and options["search"]
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": OBSERVED}
        yield {
            "type": "delta",
            "text": json.dumps({"research": kind} if len(prompts) == 1 else {kind: data(kind)}),
        }

    fake_model(fake)
    db = Store(tmp_path)
    row = await discoveries.research(db, "A paper club")
    assert row["meta"]["category"] == kind
    for category in guides.FORMATS:
        assert (render(f"discoveries/guides/{category}.md") in prompts[1]) == (category == kind)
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


def test_research_focus_is_ephemeral(tmp_path, monkeypatch, fake_model, onboarded):
    prompts = []

    async def inspect(*args):
        return None

    monkeypatch.setattr(discovery_media, "inspect", inspect)

    async def fake(mode, topic, payload, **options):
        prompts.append((options["instructions"], json.loads(payload)))
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": OBSERVED}
        raw = dict(data("activity"), place=dict(POINT, url=PAGE + "/unknown"))
        yield {"type": "delta", "text": json.dumps({"activity": raw} if len(prompts) == 1 else [])}

    fake_model(fake)
    token = "x" * 40
    app = make_app(tmp_path, token)
    db = app.state.store
    row = guides.FORMATS["activity"].article(data("activity"), OBSERVED)
    row["meta"].update(why="Private reason", topic="Private query", loved=True, reading="read")
    db.put([row])
    endpoint = "/v1/discoveries/" + row["id"] + "/research?scope=article"
    focus = "Which materials are supplied? {{ subject }} {% include 'unused.md' %}"
    with TestClient(app, headers={"Authorization": "Bearer " + token}) as client:
        assert client.post(endpoint, json={"focus": "x" * 401}).status_code == 422
        assert client.post(endpoint, json={"focus": focus}).json() == {"found": True}
    (instructions, public), (verification, citations) = prompts
    assert public["public_question"] == focus and focus not in instructions
    assert "public_question" in instructions and "public_question" not in verification
    assert focus not in str(citations) and focus not in verification
    assert "Private reason" not in str(prompts) and "Private query" not in str(prompts)
    updated = db.get(row["id"])
    assert (
        focus not in str(updated)
        and updated["meta"]["loved"]
        and updated["meta"]["reading"] == "read"
    )


async def test_editorial_art_is_labelled_and_only_from_observed_public_pages(
    monkeypatch, tmp_path, fake_model
):
    db = Store(tmp_path)
    row = guides.FORMATS["essay"].article(data("essay"), OBSERVED)
    row["meta"].update(why="Private reason", topic="Private query")
    visited = []

    async def fake(mode, topic, payload, **options):
        assert "Private reason" not in payload and "Private query" not in payload
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": OBSERVED}
        yield {
            "type": "delta",
            "text": json.dumps(
                [
                    {
                        "url": url,
                        "subject": "Paper mill",
                        "caption": "A wheel used in paper making.",
                        "credit": "Artist",
                    }
                    for url in [PAGE + "/unseen", PAGE]
                ]
            ),
        }

    fake_model(fake)

    async def inspect(target, page, direct, *, editorial):
        assert editorial
        visited.append((target["title"], page))
        return {"url": PAGE + "/image.jpg", "source": page}

    monkeypatch.setattr(discovery_media, "inspect", inspect)
    picture = await discovery_media.illustration(db, row)
    assert picture["illustration"] and picture["credit"] == "Artist"
    assert visited == [("Paper mill", PAGE)]
    row["meta"]["category"] = "book"
    assert await discovery_media.illustration(db, row) is None


async def test_illustration_can_match_a_catalogue_photo_instead_of_the_page_title(monkeypatch):
    async def fetch(url, *, image):
        if image:
            assert url == PAGE + "/wheel.jpg"
            return 600, 480
        return f"""<title>Collection item 437</title>
        <img src="{PAGE}/other.jpg" alt="Paper book">
        <img src="{PAGE}/wheel.jpg" alt="Early paper mill wheel">""".encode()

    monkeypatch.setattr(discovery_media.art, "fetch", fetch)
    row = guides.FORMATS["essay"].article(data("essay", "Model paper mill wheel"), OBSERVED)
    assert not await discovery_media.inspect(row, PAGE, None)
    photo = await discovery_media.inspect(row, PAGE, None, editorial=True)
    assert photo["url"] == PAGE + "/wheel.jpg"


def test_catalogue_art_requires_exact_object_field_and_marked_main_photo():
    body = b"""<title>Object 5</title><img src="/banner.jpg"><div>Red paper mill wheel</div>
        <div class="main-image"><a href="photo.jpg"><img src="preview.jpg"></a></div>
        <div><img src="other.jpg"></div>"""
    assert discovery_media.catalogue_images(body, PAGE, "Red paper mill wheel") == [
        "https://paper.example.org/photo.jpg",
        "https://paper.example.org/preview.jpg",
    ]
    assert not discovery_media.catalogue_images(body, PAGE, "Different paper mill")


def test_useful_overview_survives_sparse_details():
    data = {
        "name": "Paper Hall",
        "url": PAGE,
        "about": "The old mill houses a collection of handmade books.",
    }
    row = guides.FORMATS["venue"].article(data, OBSERVED)
    assert row["body"] == data["about"]
    assert row["meta"]["discovery"]["venue"]["gaps"]
    with pytest.raises(ValueError):
        guides.FORMATS["venue"].article(data, [])
