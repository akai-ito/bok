import json

from fastapi.testclient import TestClient

from parallax.answers import ChecklistOutput, checklist_request
from parallax.api import make_app


def checklist(text, split):
    out = ChecklistOutput()
    events = []
    for segment in (text[:split], text[split:]):
        out.feed(segment)
        if event := out.update():
            events.append(event)
    events.extend(out.close())
    return out.text, [e["panel"] for e in events if e["type"] == "panel"]


def test_groceries_every_cut():
    stream = "For one 23 cm tart.\n# Shopping list\n- [ ] Lemons | 5 unwaxed\n- [ ] Double cream | 150 ml"
    for cut in range(len(stream) + 1):
        body, updates = checklist(stream, cut)
        assert body == "For one 23 cm tart."
        assert updates[-1]["items"] == [
            {"label": "Lemons", "quantity": "5 unwaxed"},
            {"label": "Double cream", "quantity": "150 ml"},
        ]
        assert all(p["items"] == updates[-1]["items"][: len(p["items"])] for p in updates)


def test_previous_duplicate_format_first_week():
    text = '## Shopping list\n*Serves eight*\n**Fresh**\n- 4 lemons\n- 6 eggs\n\n@@panel {"kind":"list","title":"Shopping list","items":[{"label":"4 lemons"},{"label":"6 eggs"}]}'
    body, results = checklist(text, 39)
    assert body == "*Serves eight*"
    assert [i["label"] for i in results[-1]["items"]] == ["4 lemons", "6 eggs"]
    assert results[-1]["items"][0]["group"] == "Fresh"


def test_eager_but_no_partial_items():
    out = ChecklistOutput()
    assert not out.feed("# Groceries\n- [ ] Milk | 1")
    assert out.update() is None
    assert not out.feed(" litre\n- [ ] Must")
    assert out.update()["panel"]["items"] == [{"label": "Milk", "quantity": "1 litre"}]
    assert out.update() is None
    assert checklist_request("Make a shopping list for a lemon tart")
    assert not checklist_request("Write a shopping list as plain text")
    assert not checklist_request("Plot daily sales")


def test_one_list_in_history_and_followup(tmp_path):
    async def generated(mode, q, prompt, **options):
        if q == "Which ingredient?":
            assert "Butter" in prompt
            yield {"type": "delta", "text": "Butter."}
        else:
            assert "native interactive checklist" in prompt
            for d in ["For two.\n# Grocery list\n- [ ] Butter | 50 g\n", "- [ ] Sugar | 50 g"]:
                yield {"type": "delta", "text": d}

    token = "a" * 36
    with TestClient(
        make_app(tmp_path, token, runner=generated), headers={"Authorization": "Bearer " + token}
    ) as c:
        events = [
            json.loads(l)
            for l in c.post("/v1/chat", json={"question": "Grocery list please"}).text.splitlines()
        ]
        assert [len(e["panel"]["items"]) for e in events if e["type"] == "panel"] == [1, 2]
        thread = events[0]["thread"]
        reply = c.get("/v1/threads/" + thread).json()[0]
        assert reply["answer"] == "For two." and len(reply["result"]["panel"]["items"]) == 2
        assert (
            "Butter."
            in c.post("/v1/chat", json={"question": "Which ingredient?", "thread": thread}).text
        )
