import json

import pytest

from parallax import festivals, films, screen_media, screen_research
from parallax.store import Store

SITE = "https://film.example.org/"
CLIP = "https://www.youtube.com/watch?v=VId_eo-a123"
MOVIE = {"kind": "movie", "name": "The Crossing", "year": "2021", "url": SITE, "about": "A bridge."}
RECORD = {"title": "The Crossing | Official Trailer (2021)", "author_name": "Studio"}
LINKS = [{"url": SITE}]


def test_embedded_id_and_calendar_recheck_are_bounded():
    assert screen_media.video_link(CLIP + "&list=abc") == CLIP
    assert screen_media.video_link("https://youtu.be/VId_eo-a123") == CLIP
    assert not screen_media.video_link(CLIP + "&v=another")
    assert not screen_media.video_link(CLIP.replace(".com/", ".com.evil.org/"))
    assert not screen_media.video_link(CLIP + "'")
    archive = SITE + "?start=2026-01-01&end=2026-01-10"
    assert screen_research.public_page(archive) == archive
    assert not screen_research.public_page(archive + "&token=secret")


@pytest.mark.parametrize(
    "suffix", ["Season 2", "Reaction", "Fan made", "Remake (2024)", "GamePlay"]
)
def test_reject_misleading_clips(suffix):
    assert not screen_media.matches_video(
        {"title": "The Crossing", "year": "2021"},
        {},
        {"title": "The Crossing Trailer " + suffix, "author_name": "Studio"},
    )


async def test_public_research_and_provider_match(tmp_path, monkeypatch, fake_model):
    async def runner(mode, topic, payload, **kwargs):
        assert "Private context" not in payload
        assert json.loads(payload)["works"][0]["title"] == topic
        assert "Match each supplied work independently" in kwargs["instructions"]
        assert topic == MOVIE["name"] and mode == "codex"
        yield {"type": "tool", "label": "Web search", "state": "finished", "links": LINKS}
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "works": [
                        {
                            "title": topic,
                            "videos": [
                                {"url": CLIP, "channel": "Studio", "title": RECORD["title"]}
                            ],
                        }
                    ]
                }
            ),
        }

    fake_model(runner)

    async def metadata(_, url):
        assert url == CLIP
        return RECORD

    monkeypatch.setattr(screen_media, "metadata", metadata)
    row = films.article(MOVIE | {"gaps": ["Trailer unconfirmed", "UK rating missing"]}, LINKS)
    row["meta"]["why"] = "Private context"
    row["meta"]["discovery"]["images"] = [{"url": SITE + "still.jpg"}]
    data = await screen_research.complete(Store(tmp_path), row)
    film = data["meta"]["discovery"]["film"]
    assert film["trailer"] == CLIP and film["gaps"] == ["UK rating missing"]


async def test_keep_art_link_only_to_checked_work_and_omit_unrelated_trailer(monkeypatch):
    async def metadata(_, url):
        return RECORD

    monkeypatch.setattr(screen_media, "metadata", metadata)
    data = {
        "name": "City Weekend",
        "url": SITE,
        "about": "A programme of shorts.",
        "programme": {
            "year": 2025,
            "url": SITE,
            "picks": [{"title": "Still", "url": SITE}, {"title": "Ocean", "url": SITE}],
        },
    }
    first = festivals.article(data, LINKS)
    pick = first["meta"]["discovery"]["festival"]["programme"]["picks"][0]
    pick["art"] = {"title": "Still", "url": SITE + "still.jpg", "source": SITE}
    choices = [
        {"title": "Still", "videos": [{"url": CLIP}], "pages": [SITE + "one"]},
        {"title": "Ocean", "pages": [SITE + "unseen"]},
    ]
    row = await screen_media.enrich(
        festivals.article(data, LINKS), choices, [{"url": SITE + "one"}], first
    )
    one, two = row["meta"]["discovery"]["festival"]["programme"]["picks"]
    assert one["art"] == pick["art"] and one["detailUrl"] == SITE + "one"
    assert not one["trailer"] and not two["detailUrl"] and not two.get("art")


async def test_provider_network_failure_does_not_hide_work(monkeypatch):
    async def fail(*args):
        return None

    monkeypatch.setattr(screen_media, "metadata", fail)
    row = films.article(MOVIE | {"trailer": CLIP}, LINKS + [{"url": CLIP}])
    result = await screen_media.enrich(row, [], [])
    assert result["body"] == MOVIE["about"]
    assert result["meta"]["discovery"]["film"]["trailer"] is None
