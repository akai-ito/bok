import json

import pytest
from fastapi.testclient import TestClient

from parallax.api import make_app
from parallax.engine import ModelError

KEY = "x" * 44
CARD = {
    "item": 0,
    "thought": "Brief without losing the point",
    "clue": "The point remains clear.",
    "alternatives": [
        {"phrase": "terse", "meaning": "Brief but perhaps abrupt."},
        {"phrase": "vague", "meaning": "Unclear."},
    ],
    "phrase": "concise",
    "meaning": "Brief and clear.",
    "challenge": "Describe a short, clear report.",
    "example": "The report was concise.",
}


@pytest.mark.parametrize("bad", ["NONE", "not json", "gateway", "revealed", "absent", "link", "ok"])
def test_isolated_practice(tmp_path, bad):
    seen = []

    async def run(mode, query, prompt, **options):
        seen.append((mode, prompt, options))
        if bad == "gateway":
            raise ModelError("Private diagnostics")
        result = {**CARD}
        if bad == "revealed":
            result["challenge"] = "Use concise in a sentence."
        if bad == "absent":
            result["example"] = "The report was short."
        if bad == "link":
            result["example"] = "Try https://example.com/concise"
        yield {"type": "delta", "text": "earlier"}
        yield {"type": "revision"}
        yield {"type": "delta", "text": bad if bad in ("NONE", "not json") else json.dumps(result)}

    with TestClient(
        make_app(tmp_path, KEY, runner=run), headers={"Authorization": "Bearer " + KEY}
    ) as c:
        for payload in [
            {"thought": "  "},
            {"thought": "x" * 401},
            {"thought": "One phrase", "all": True},
        ]:
            assert c.post("/v1/practice", json=payload).status_code == 422
        assert not seen
        response = c.post("/v1/practice", json={"thought": "Saying it clearly in just a few words"})
        assert len(seen) == 1
        mode, prompt, options = seen[0]
        assert mode == "studio" and options["search"] is False and options.get("assistant") is None
        assert "Saying it clearly" in prompt
        if bad == "ok":
            assert response.json() == {
                "card": {k: v for k, v in CARD.items() if k != "item"},
                "source": "typed",
            }
        elif bad == "NONE":
            assert response.json() == {"card": None}
        else:
            assert response.status_code == 502
            assert "Private diagnostics" not in response.text
        assert not c.get("/v1/home").json()["recent"]


def test_scope_and_feedback(tmp_path):
    from parallax.store import Store

    seen = []

    async def run(mode, query, prompt, **options):
        assert mode == "studio" and not options["search"] and not options.get("assistant")
        seen.append(prompt)
        yield {
            "type": "delta",
            "text": json.dumps(
                {"fits": True, "note": "Brief suits the setting."}
                if "sentence below" in prompt
                else CARD
            ),
        }

    with TestClient(
        make_app(tmp_path, KEY, runner=run), headers={"Authorization": "Bearer " + KEY}
    ) as c:
        db = Store(tmp_path)
        for index, (kind, meta, body) in enumerate(
            [
                ("discovery", {}, "allowed"),
                ("mail", {}, "unselected"),
                ("discovery", {"reading": "hidden"}, "hidden"),
                ("saved", {"restricted": True}, "private"),
                ("saved", {}, "account code 932564"),
            ]
        ):
            db.put(
                [
                    {
                        "kind": kind,
                        "title": "story",
                        "source": "example",
                        "date": "2026-06-01",
                        "body": body + " A museum has kept a collection of model trains for years.",
                        "id": str(index),
                        "meta": meta,
                    }
                ]
            )
        assert c.post("/v1/practice", json={"sources": ["messages"]}).json() == {"card": None}
        assert not seen
        r = c.post("/v1/practice", json={"sources": ["reading"]})
        assert r.json()["source"] == "reading" and "allowed" in seen[-1]
        assert all(
            s not in seen[-1] for s in ["unselected", "hidden", "932564", "private A museum"]
        )
        assert c.post(
            "/v1/practice", json={"sources": ["reading"], "avoid": ["Concise"]}
        ).json() == {"card": None}
        assert (
            c.post("/v1/practice", json={"thought": "Do both", "sources": ["messages"]}).status_code
            == 422
        )
        fields = {k: CARD[k] for k in ["phrase", "meaning", "challenge"]}
        r = c.post("/v1/practice/check", json={**fields, "sentence": "My notes were concise."})
        assert r.json()["fits"] and "allowed" not in seen[-1] and "My notes" in seen[-1]
