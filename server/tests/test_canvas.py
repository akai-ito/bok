import json
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from parallax import canvas, live_voice
from parallax.api import make_app
from parallax.models import codex as provider
from parallax.prompts import ASSISTANT, TASK

HEADER = {"Authorization": "Bearer " + "k" * 44}
START = 'function Answer() { const [camera,setCamera]=useState(false,"camera"); return (<Col>\n<Check label="Camera" checked={camera} onChange={setCamera}/>'
END = "<Value>{camera ? 490 : 1000} g left</Value></Col>); }"


@pytest.mark.parametrize("chunks", [1, 8, 27])
async def test_prefix(chunks):
    out = canvas.Stream(uuid4(), None)
    text = "Packing\n```bok\n" + START + "\n" + END + "\n```\n"
    events = [e for i in range(0, len(text), chunks) async for e in out.feed(text[i : i + chunks])]
    assert "".join(e.get("text", "") for e in events).strip() == "Packing"
    views = [e["canvas"] for e in events if "canvas" in e]
    assert len(views) >= 2 and not views[0]["complete"] and views[-1]["complete"]
    assert "h(Check," in views[0]["script"] and "h(Value," not in views[0]["script"]
    assert "h(Value," in views[-1]["script"]


def test_messages(tmp_path, fake_model, onboarded):
    prompts = []

    async def runner(mode, task, prompt, **kwargs):
        prompts.append(json.loads(prompt))
        assert kwargs["base_instructions"] == ASSISTANT
        assert "bok-update" in kwargs["instructions"]
        assert "Check(label,checked,onChange)" in kwargs["instructions"]
        assert "add one lens" not in kwargs["instructions"]
        assert START not in kwargs["instructions"]
        yield {"type": "delta", "text": "Camera bag\n```bok-update\n" + START}
        yield {"type": "delta", "text": END + "\n```"}

    fake_model(runner)
    with TestClient(make_app(tmp_path, "k" * 44), headers=HEADER) as client:
        thread = str(uuid4())

        def send(**kw):
            data = {"native_answers": True, "question": "add one lens", "thread": thread, **kw}
            r = client.post("/v1/chat", json=data)
            assert r.status_code == 200
            rows = [json.loads(line) for line in r.iter_lines() if line]
            assert rows[-1]["type"] == "done", rows[-1]
            return rows[-1]["canvas"]

        view = send()
        edits = {"id": view["id"], "values": '{"camera":true}'}
        assert send(edits=edits)["id"] == view["id"]
        assert prompts[-1]["current_view"]["values"] == {"camera": True}
        assert send(thread=str(uuid4()), edits=edits)["id"] != view["id"]
        assert "current_view" not in prompts[-1]
        stored = client.get("/v1/threads/" + thread).json()
        assert stored[0]["result"]["canvas"] == view and "function" not in stored[0]["answer"]
        assert (
            send(thread=None, temporary=True, temporary_view={**edits, "source": view["source"]})[
                "id"
            ]
            == view["id"]
        )


async def test_call_edits(tmp_path, monkeypatch):
    calls = []

    async def codex(prompt, model, **kwargs):
        calls.append(json.loads(prompt))
        assert kwargs["base_instructions"] == TASK
        assert "raw function only" in kwargs["instructions"]
        assert "Check(label,checked,onChange)" in kwargs["instructions"]
        assert START not in kwargs["instructions"]
        assert not kwargs["search"] and kwargs["assistant"] is None
        yield {"type": "delta", "text": START}
        yield {"type": "delta", "text": END}

    monkeypatch.setattr(provider, "stream", codex)
    db = make_app(tmp_path, "k" * 44).state.store
    call = live_voice.LiveInput(live_voice.Offer(sdp="v=0\r\n", native_answers=True), db)
    call.log.spoken("user", "Make me a packing list")
    owner = call.log.current
    assert (await call.answer(owner, {"request": "camera", "update": False}))[2]
    assert not call.updates.get_nowait()["turn"]["result"]["canvas"]["complete"]
    assert call.updates.get_nowait()["turn"]["result"]["canvas"]["complete"]
    call.log.spoken("assistant", "Here it is.")
    edits = canvas.Edits(id=call.view["id"], values='{"camera":true}')
    call.edit(live_voice.CallValues(call=uuid4(), thread=call.log.thread, revision=2, edits=edits))
    call.edit(
        live_voice.CallValues(
            call=uuid4(),
            thread=call.log.thread,
            revision=1,
            edits=canvas.Edits(id=edits.id, values="{}"),
        )
    )
    assert call.view["values"] == {"camera": True}
    call.log.spoken("user", "include a lens")
    assert (await call.answer(call.log.current, {"request": "lens", "update": True}))[2]
    assert calls[0] == {"request": "camera"}
    assert calls[1]["request"] == "lens"
    assert calls[1]["current_view"]["values"] == {"camera": True}
    assert call.view["id"] == owner.turn and call.view["values"] == {"camera": True}
    assert canvas.context(db, call.log.thread, edits)["values"] == {"camera": True}


async def test_bad_source():
    out = canvas.Stream(uuid4(), None)
    with pytest.raises(provider.ModelError):
        async for _ in out.feed("```bok\nfunction Answer(){return <Col><Invented /></Col>}\n```"):
            pass


def kit(*names):
    state = "".join(f'const [{n}, set{n}] = useState(false, "{n}");\n' for n in names)
    return (
        "function Answer() {\n"
        + state
        + "return <Col>\n"
        + "".join(
            f'<Check label="{n.title()}" checked={{{n}}} onChange={{set{n}}}/>\n' for n in names
        )
    )


async def test_checklist_extension_keeps_edits_even_with_ordinary_fence():
    previous = {
        "id": str(uuid4()),
        "source": kit("camera", "battery", "lens") + "</Col>}",
        "values": {"camera": True, "battery": False, "lens": True},
    }
    stream = canvas.Stream(uuid4(), previous)
    start, more = kit("battery", "camera", "lens", "cloth").split('<Check label="Lens"')
    assert not [item async for item in stream.feed("```bok\n" + start)]
    stream.last_at = 0
    events = [item async for item in stream.feed('<Check label="Lens"' + more)]
    assert events and not events[0]["canvas"]["complete"]
    events.extend([item async for item in stream.feed("</Col>}\n```")])
    assert events[-1]["canvas"]["complete"]
    assert {e["canvas"]["id"] for e in events} == {previous["id"]}


@pytest.mark.parametrize("change", ["different", "fresh-keys", "unchanged", "no-edits"])
async def test_similar_checkboxes_do_not_imply_a_shared_task(change):
    previous = {
        "id": str(uuid4()),
        "source": kit("camera", "battery") + "</Col>}",
        "values": {"camera": True},
    }
    next_body = kit("camera", "battery", "lens")
    if change == "different":
        next_body = next_body.replace('label="Camera"', 'label="Rent camera"')
    elif change == "fresh-keys":
        next_body = next_body.replace('"camera"', '"otherCamera"')
    elif change == "unchanged":
        next_body = kit("camera", "battery")
    else:
        previous["values"] = {}
    turn = uuid4()
    stream = canvas.Stream(turn, previous)
    result = [e async for e in stream.feed("```bok\n" + next_body + "</Col>}\n```")]
    assert result[-1]["canvas"]["id"] == str(turn)
