import json

import pytest

from parallax import discoveries, travel
from parallax import travel_assets as assets
from parallax.database.settings import save as save_settings
from parallax.discovery_context import consider
from parallax.mail import identifier
from parallax.store import Store, stamp

SITE = "https://park.example.org/"
GUIDE = SITE + "green-loop/"
LINKS = [{"url": SITE}, {"url": GUIDE}]
STOP = {"name": "Green Lake", "url": GUIDE, "note": "Look for the island."}
TRIP = {
    "title": "Around the lake",
    "label": "The lake",
    "url": GUIDE,
    "about": "The path starts by the quayside.",
    "facts": ["Two hours"],
    "stops": [STOP, STOP | {"name": "Old Bridge", "url": SITE + "missing"}],
    "visit": [{"title": "Bus", "text": "Daily", "url": SITE + "bus"}],
}
DATA = {
    "name": "Fells",
    "region": "The North",
    "url": SITE,
    "about": "The river cuts a path through this high valley.",
    "center": [51, 1],
    "experiences": [TRIP, TRIP | {"label": "Boat", "url": SITE + "missing"}],
}
GPX = b"""<gpx xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>
  <trkpt lat="51" lon="1"><ele>25</ele></trkpt>
  <trkpt lat="51.01" lon="1"><ele>48</ele></trkpt>
  <trkpt lat="51.01" lon="1.01"><ele>26</ele></trkpt>
</trkseg></trk></gpx>"""


def test_unobserved_places_and_transport_are_omitted():
    row = travel.article(DATA, LINKS)
    trips = row["meta"]["discovery"]["travel"]["experiences"]
    assert len(trips) == 1
    assert len(trips[0]["stops"]) == 1 and not trips[0]["visit"] and trips[0]["gaps"]
    with pytest.raises(ValueError):
        travel.article(DATA, [{"url": "https://unrelated.example.org/"}])


def test_track_needs_one_continuous_local_path_and_exact_source():
    assert assets.track(GPX, [51, 1])["elevations"] == [25, 48, 26]
    assert assets.track(GPX, [40, 1]) is None
    assert assets.track(GPX.replace(b"</trkseg>", b"</trkseg><trkseg/>"), [51, 1]) is None
    assert assets.track(GPX.replace(b"51.01", b"nan"), [51, 1]) is None
    d = assets.Downloads(GUIDE)
    d.feed('<a href="https://outside.example.org/walk.gpx"/><a href="/riverside.gpx"/>')
    assert d.files == {SITE + "riverside.gpx"}


def test_namesakes_are_never_selected_on_name_alone():
    def entity(lat):
        data = {"latitude": lat, "longitude": 1, "globe": "http://www.wikidata.org/entity/Q2"}
        return {
            "labels": {"en": {"value": "Green Lake"}},
            "claims": {"P625": [{"mainsnak": {"datavalue": {"value": data}}}]},
        }

    stop = STOP | {"aliases": []}
    assert assets.match(stop, {"Q1": entity(51), "Q2": entity(40)}, [51, 1])[:2] == ([51, 1], "Q1")
    assert not assets.match(stop, {"Q1": entity(51), "Q2": entity(51.1)}, [51, 1])
    assert not assets.match(stop, {"Q1": entity(44)}, [51, 1])


async def test_automatic_requested_and_backfill_keep_choices(tmp_path, monkeypatch, fake_model):
    db = Store(tmp_path)
    save_settings(tmp_path, {"complete": True, "background": True})

    async def runner(mode, query, payload, **opts):
        if mode == "studio":
            yield {
                "type": "delta",
                "text": json.dumps(
                    [
                        {
                            "item": 1,
                            "category": "travel",
                            "subject": "Fells",
                            "public": True,
                            "why": "Private reason.",
                        }
                    ]
                ),
            }
            return
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        if "public_topic" in json.loads(payload):
            yield {"type": "delta", "text": json.dumps({"research": "travel"})}
            return
        assert "Private reason" not in payload and "destination" in opts["instructions"]
        yield {"type": "delta", "text": json.dumps({"travel": DATA})}

    fake_model(runner)

    async def geo(_, stops, center):
        stops[0].update(
            point=[51, 1], photo={"title": "Lake", "url": SITE + "a.jpg", "source": SITE}
        )

    async def fetch(url, *, image):
        return b'<a href="riverside.gpx"></a>'

    async def gpx(url, **kwargs):
        assert kwargs["gpx"]
        return "application/gpx+xml", GPX

    monkeypatch.setattr(assets, "landmarks", geo)
    monkeypatch.setattr(travel.art, "fetch", fetch)
    monkeypatch.setattr(travel.art, "_fetch", gpx)
    msg = {
        "id": "one",
        "kind": "message",
        "title": "",
        "body": "Visit Fells",
        "date": stamp(),
        "meta": {},
        "source": "Example",
    }
    db.put([msg])
    await consider(tmp_path, db, {"new": [dict(msg, text=msg["body"])]})
    manual = await discoveries.research(Store(tmp_path / "manual"), "Fells")
    auto = db.get(manual["id"])
    for row in (manual, auto):
        d = row["meta"]["discovery"]
        trip = d["travel"]["experiences"][0]
        assert trip["track"]["points"][0] == [51, 1]
        assert d["images"][0] == trip["stops"][0]["photo"]
    discoveries.respond(db, auto["id"], "saved")
    discoveries.respond(db, auto["id"], "read")

    async def missing(*args):
        raise TimeoutError

    monkeypatch.setattr(assets, "landmarks", missing)
    assert await travel.refresh(db, auto)
    new = db.get(auto["id"])
    assert new["date"] == auto["date"] and new["meta"]["reading"] == "read"
    details = new["meta"]["discovery"]
    assert details["origins"] == ["one"] and details["images"]
    assert db.get(identifier("saved", auto["id"]))["meta"]["discovery"] == details
