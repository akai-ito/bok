import json

from test_editions import story

from parallax import discoveries, discovery_editor, editions
from parallax.store import Store


async def test_editor_excludes_private_fields_and_does_not_reroll_on_read(tmp_path):
    db = Store(tmp_path)
    pair = [story("Graphite", "book"), story("Portraits", "film")]
    pair[0]["meta"]["why"] = "Private notes"
    db.put([*pair, story("Hidden subject", state="hidden"), story("Finished", state="read")])
    calls = []

    async def run(mode, topic, prompt, **opts):
        assert mode == "studio" and not opts["search"] and opts["structured"]
        assert not any(
            t in prompt for t in ("Private notes", "Hidden subject", "Finished", "origins")
        )
        calls.append(True)
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "lead": 1,
                    "reason": "See a single pencil mark twice.",
                    "question": "What can a pencil mark tell us in a portrait?",
                    "parts": [
                        {"n": 1, "quote": pair[0]["body"]},
                        {"n": 2, "quote": pair[1]["body"]},
                    ],
                }
            ),
        }

    async def checked(_, proposal, rows):
        assert len(rows) == 2
        return proposal

    await discovery_editor.edit(db, run, checked)
    assert editions.edition(db)["connection"]
    discoveries.respond(db, pair[1]["id"], "read")
    await discovery_editor.edit(db, run, checked)
    assert len(calls) == 1
    assert editions.edition(db)["connection"] is None


def test_two_different_sections_and_exact_evidence_required():
    a, b = story("One"), story("Two")
    data = {
        "question": "Which line came first?",
        "parts": [{"n": 1, "quote": a["body"]}, {"n": 2, "quote": b["body"]}],
    }
    for r in (a, b):
        discoveries.feed_item(r)
    assert not discovery_editor.pitch(json.dumps(data), [a, b])
    b["meta"]["category"] = "venue"
    data["parts"][0]["quote"] = "A plausible but fabricated comparison."
    assert not discovery_editor.pitch(json.dumps(data), [a, b])
