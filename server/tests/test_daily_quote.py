import json

from fastapi.testclient import TestClient

from parallax import api
from parallax.models import metrics


def rejected_quotes(reason):
    return sum(
        sample.value
        for family in metrics.registry.collect()
        for sample in family.samples
        if sample.name == "bok_model_attempts_total"
        and sample.labels["task"] == "daily_quote"
        and sample.labels["outcome"] == "rejected"
        and sample.labels["reason"] == reason
    )


def test_quote_context_avoids_assuming_interests_and_another_changes_direction(
    tmp_path, fake_model, onboarded
):
    prompts = []
    instructions = []
    choices = ["A blue gate.", "“A BLUE gate!”", "The tide rose."]

    async def choose(mode, query, prompt, **options):
        prompts.append(prompt)
        instructions.append(options["instructions"])
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "text": choices[len(prompts) - 1],
                    "author": "Other writer" if len(prompts) == 3 else "Example author",
                    "source": "[Sample book](https://example.org/work)",
                    "reason": "A crisp image.",
                }
            ),
        }

    fake_model(choose)
    svc = api.make_app(tmp_path, "x" * 40)
    db = svc.state.store
    for turn, thread, question in [
        ("a", "one", "I love fables"),
        ("b", "one", "Anything about gates?"),
        ("c", "two", "Previously discussed topic"),
        ("d", "three", "Background summary"),
    ]:
        db.chats.begin(turn, thread, question)
        db.chats.finish(turn, "An answer", {"status": "complete", "update": turn == "d"})
    db.chats.edit("two", archived=True)
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        assert client.get("/v1/quote").json()["text"] == choices[0]
        assert json.loads(prompts[0].splitlines()[-1]) == ["I love fables"]
        assert "asked for another quote" not in instructions[0]
        assert "I love fables" not in instructions[0]
        before = rejected_quotes("repeated_passage")
        assert client.post("/v1/quote", json={}).json()["text"] == choices[2]
        assert rejected_quotes("repeated_passage") == before + 1
        assert len(prompts) == 3
        second = json.loads(prompts[1].splitlines()[-1])
        assert "asked for another quote" in instructions[1]
        assert second == [
            {
                "day": prompts[0].splitlines()[0].split()[-1],
                "text": choices[0],
                "author": "Example author",
                "source": "Sample book",
            }
        ]
        assert "example.org" not in prompts[1]
        assert "A crisp image" not in prompts[1]


def test_daily_reading_uses_current_guide_and_rotates_authors(tmp_path, fake_model, onboarded):
    prompts = []

    async def choose(mode, query, prompt, **options):
        prompts.append(prompt)
        yield {
            "type": "delta",
            "text": json.dumps(
                {
                    "text": f"Different line {len(prompts)}",
                    "author": ["A. Lake", "A LAKE", "J. Stone"][len(prompts) - 1],
                    "source": "A book",
                    "reason": "A detail.",
                }
            ),
        }

    fake_model(choose)
    svc = api.make_app(tmp_path, "x" * 40)
    db = svc.state.store
    db.chats.begin("a", "one", "Routine test prompt")
    db.chats.finish("a", "Answer", {"status": "complete"})
    guide = tmp_path / "memory/topics/daily-reading.md"
    guide.parent.mkdir(exist_ok=True, parents=True)
    guide.write_text("# Daily reading\n\nWit and surprise")
    with TestClient(svc, headers={"Authorization": "Bearer " + "x" * 40}) as client:
        assert client.get("/v1/quote").json()["author"] == "A. Lake"
        assert "Wit and surprise" in prompts[0]
        assert "Routine test prompt" not in prompts[0]
        guide.write_text("Short observations")
        before = rejected_quotes("repeated_author")
        assert client.post("/v1/quote", json={}).json()["author"] == "J. Stone"
        assert rejected_quotes("repeated_author") == before + 1
        assert "Short observations" in prompts[2]
