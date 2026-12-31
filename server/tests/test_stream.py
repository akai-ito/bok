import json

import pytest
from fastapi.testclient import TestClient

from parallax.api import make_app

KEY = "k" * 44
HEADERS = {"Authorization": "Bearer " + KEY}


@pytest.mark.parametrize("question", ["Plain text only", "A list in Markdown", "No widgets please"])
def test_text_request_remains_user_input_with_native_capabilities(
    tmp_path, question, fake_model, onboarded
):
    async def respond(mode, query, prompt, **options):
        assert json.loads(prompt)["request"] == question
        assert "Honour requests for text only" in options["instructions"]
        assert "bok-update" in options["instructions"]
        assert options["schema"] is None
        yield {"type": "delta", "text": "Tea and milk."}

    fake_model(respond)
    with TestClient(make_app(tmp_path, KEY), headers=HEADERS) as client:
        data = {"native_answers": True, "question": question}
        reply = client.post("/v1/chat", json=data)
        events = [json.loads(line) for line in reply.iter_lines()]
        assert events[-1]["type"] == "done"
        assert "canvas" not in events[-1]


def test_revision_discards_earlier_drawing_and_replays_only_final_text(
    tmp_path, fake_model, onboarded
):
    async def respond(mode, query, prompt, **options):
        assert "bok-update" in options["instructions"]
        yield {
            "type": "delta",
            "text": "Earlier\n```bok\nfunction Answer(){return <Col><Text>Tea</Text></Col>}\n```",
        }
        yield {"type": "revision"}
        yield {"type": "delta", "text": "Updated."}

    fake_model(respond)
    with TestClient(make_app(tmp_path, KEY), headers=HEADERS) as client:
        data = {"native_answers": True, "question": "Tea?"}
        events = [json.loads(line) for line in client.post("/v1/chat", json=data).iter_lines()]
        assert [e["type"] for e in events] == [
            "start",
            "delta",
            "canvas",
            "revision",
            "delta",
            "done",
        ]
        assert "canvas" not in events[-1]
        turn = client.get("/v1/threads/" + events[0]["thread"]).json()[0]
        assert turn["answer"] == "Updated."
        assert "canvas" not in turn["result"]
