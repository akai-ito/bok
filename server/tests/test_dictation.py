import json

import pytest
from fastapi.testclient import TestClient

from parallax import dictation as d
from parallax.api import make_app

KEY = "d" * 48
PATH = "/v1/voice/refine"


def client(run, tmp_path):
    return TestClient(
        make_app(tmp_path, KEY, runner=run), headers={"Authorization": "Bearer " + KEY}
    )


def test_clarify_then_edit_privately(tmp_path):
    async def run(mode, _, prompt, **options):
        assert mode == "studio" and not options["search"] and options["effort"] == "off"
        assert not options.get("assistant")
        request = json.loads(prompt.removeprefix(d.EDITOR))
        assert request["text"] == "Move closer with the camera fixed."
        if not request["answers"]:
            result = {
                "questions": [{"question": "What changes?", "choices": ["Viewpoint", "Framing"]}],
                "draft": "This guess must be hidden.",
            }
        else:
            assert request["answers"][0]["answer"] == "Framing"
            result = {"draft": "Tighten the framing without moving the camera."}
        yield {"type": "delta", "text": json.dumps(result)}

    data = {"text": "Move closer with the camera fixed."}
    with client(run, tmp_path) as c:
        assert c.post(PATH, json=data, headers={"Authorization": ""}).status_code == 401
        assert c.post(PATH, json={"text": " "}).status_code == 422
        first = c.post(PATH, json=data).json()
        assert not first["draft"] and len(first["questions"]) == 1
        q = first["questions"][0]
        data["answers"] = [{"question": q["question"], "answer": q["choices"][1]}]
        second = c.post(PATH, json=data).json()
        assert second["draft"] == "Tighten the framing without moving the camera."
        assert not second["questions"]
        assert not c.get("/v1/search", params={"q": "camera"}).json()


def test_instruction_once_and_invalid_edits():
    req = d.Dictation(text="Make a plan", recipient="Another AI")
    r = d.parse(json.dumps({"draft": "Draw the plan.\n" + d.REQUIRED}), req)
    assert r.draft.count(d.REQUIRED) == 1
    for bad in [{}, {"draft": " "}, {"questions": [{"question": "Which?"}] * 4}]:
        with pytest.raises(ValueError):
            d.parse(json.dumps(bad), req)


def test_dictation_context_only_for_spoken_turn(tmp_path):
    prompts = []

    async def run(mode, question, prompt, **options):
        prompts.append(prompt)
        assert question == "Describe a play."
        yield {"type": "delta", "text": "A one-act comedy."}

    with client(run, tmp_path) as c:
        for flag in [True, False]:
            r = c.post("/v1/chat", json={"question": "Describe a play.", "dictated": flag})
            assert r.status_code == 200
            assert (d.SPEECH_CONTEXT in prompts[-1]) == flag
