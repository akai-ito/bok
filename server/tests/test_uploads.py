"""Synthetic chat files. No server account, provider or model connection."""

import asyncio
import base64
import io
import json
from unittest.mock import Mock
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from parallax import agent, api, uploads
from parallax.database.settings import save as save_settings
from parallax.models import codex, studio

KEY = "x" * 40
HEADERS = {"Authorization": "Bearer " + KEY}


def upload(name, data):
    return {"name": name, "data": base64.b64encode(data).decode()}


def photo(fmt):
    buf = io.BytesIO()
    Image.new("RGB", (70, 45), "blue").save(buf, fmt)
    return buf.getvalue()


def ask(c, files, **kwargs):
    response = c.post("/v1/chat", json={"question": "Check the files", "uploads": files, **kwargs})
    assert response.status_code == 200
    return [json.loads(line) for line in response.text.splitlines()]


@pytest.fixture(autouse=True)
def ready(tmp_path, monkeypatch):
    save_settings(tmp_path, {"complete": True, "chat_full": True})
    monkeypatch.setattr(studio, "STUDIO", "")


def client(home):
    return TestClient(api.make_app(home, KEY), headers=HEADERS)


def test_submit_snapshot_follow_up_replay_and_delete(tmp_path, fake_model):
    input_file = upload('Test, "quoted" note.txt', b"First")
    expected = [input_file, upload(input_file["name"], b"Second")]
    prompts = []

    async def model(mode, query, prompt, assistant, **opts):
        context = json.loads(prompt)
        prompts.append(context)
        if len(prompts) == 1:
            for item in context["uploads"]:
                assert input_file["data"] not in prompt
                data, _, ok = assistant.call("inspect_file", {"path": item["path"]})
                assert ok and json.loads(data)["text"] in ("First", "Second")
            (assistant.workspace / "assistant.txt").write_text("Separate")
            assert assistant.call("publish_file", {"path": "assistant.txt"})[2]
        yield {"type": "delta", "text": "Done"}

    fake_model(model)
    with client(tmp_path) as c:
        turn = str(uuid4())
        start, *_, done = ask(c, expected, turn=turn)
        assert done["type"] == "done"
        first, second = done["uploads"]
        assert first["name"] == second["name"] == input_file["name"]
        assert first["path"] != second["path"] and first["id"] != second["id"]
        assert set(first) == {"id", "path", "name", "bytes"} and first["bytes"] == 5
        thread = "/v1/threads/" + start["thread"]
        saved = c.get(thread).json()[-1]["result"]
        assert saved["uploads"] == prompts[0]["uploads"] == done["uploads"]
        assert saved["files"] == done["files"] and len(saved["files"]) == 1
        assert c.get(f"/v1/turns/{turn}/stream").json()["uploads"] == done["uploads"]
        assert ask(c, expected, turn=turn)[-1]["uploads"] == done["uploads"]
        assert len(prompts) == 1
        changed = {"question": "Check the files", "turn": turn, "uploads": [input_file]}
        assert c.post("/v1/chat", json=changed).status_code == 409
        assert len(list((tmp_path / "files").iterdir())) == 3
        ask(c, [], thread=start["thread"])
        assert prompts[1]["prior"][0]["uploads"] == done["uploads"]
        original = tmp_path / "workspace" / first["path"]
        original.write_text("Edited")
        url = "/v1/files/" + first["id"]
        assert c.get(url).content == b"First"
        assert c.get(url, headers={"Authorization": "invalid"}).status_code == 401
        assert c.get("/v1/files/" + second["id"]).content == b"Second"
        assert c.delete(thread).status_code == 200
        assert c.get(url).status_code == 404 and not original.exists()
        assert c.get("/v1/files/" + done["files"][0]["id"]).content == b"Separate"


@pytest.mark.parametrize("temporary", [True, False])
def test_models_can_inspect_images_pdf_and_text(tmp_path, temporary, fake_model):
    files = [
        upload("picture.JPEG", photo("JPEG")),
        upload("art.png", photo("PNG")),
        upload("letter.pdf", photo("PDF")),
        upload("notes.md", b"a" * 18000 + b"tail"),
        upload("sample.json", b"{}"),
        upload("list.csv", b"x,y"),
    ]

    async def model(mode, query, prompt, assistant, **opts):
        data = json.loads(prompt)
        docs = data["uploads"]
        assert len(docs) == 6
        assert "inspect_file" in opts["instructions"]
        assert "picture.JPEG" not in opts["instructions"]
        assert data["photo_links"] == {"current": ["bok-upload:1", "bok-upload:2"]}
        if temporary:
            assert not assistant.full
            assert [t["name"] for t in assistant.catalog(studio=True)] == ["inspect_file"]
            assert not assistant.call("shell", {"command": "pwd"})[2]
            assert not assistant.call("inspect_file", {"path": "../bok.sqlite"})[2]
        for i, item in enumerate(docs):
            assert "data" not in item
            page = 2 if i == 3 else 1
            result, image, ok = assistant.call("inspect_file", {"path": item["path"], "page": page})
            assert ok, result
            if i < 3:
                assert Image.open(io.BytesIO(base64.b64decode(image))).format == "JPEG"
                if i == 2:
                    assert json.loads(result)["pages"] == 1
            else:
                assert not image and json.loads(result)["text"] == ["tail", "{}", "x,y"][i - 3]
        yield {"type": "delta", "text": "Read"}

    fake_model(model)
    with client(tmp_path) as c:
        start, *_, end = ask(c, files, temporary=temporary)
        assert end["type"] == "done", end
        if temporary:
            assert "uploads" not in end
            assert not (tmp_path / "workspace").exists() and not (tmp_path / "files").exists()
            assert not c.app.state.store.chats.history(start["thread"])
            with c.app.state.store.db() as conn:
                assert not conn.execute("SELECT * FROM tool_runs").fetchall()
        else:
            assert len(end["uploads"]) == 6


def test_markers_exclude_documents_and_disambiguate_a_reformatted_answer(tmp_path, fake_model):
    prompts = []

    async def model(mode, query, prompt, **opts):
        prompts.append(json.loads(prompt))
        assert "bok-upload:" not in opts["instructions"]
        assert ("thumbnail" in opts["instructions"]) == ("photo_links" in prompts[-1])
        yield {"type": "delta", "text": "Done"}

    fake_model(model)
    with client(tmp_path) as c:
        files = [upload("first.txt", b"note"), upload("second.png", photo("PNG"))]
        start, *_, done = ask(c, files)
        assert prompts[0]["photo_links"] == {"current": ["bok-upload:2"]}
        image = done["uploads"][1]
        assert ask(c, [], thread=start["thread"])[-1]["type"] == "done"
        assert prompts[1]["photo_links"] == {"prior": ["bok-upload:" + image["id"]]}
        assert ask(c, [files[0]])[-1]["type"] == "done"
        assert "photo_links" not in prompts[2]
        assert ask(c, files, question="Plain text only")[-1]["type"] == "done"
        assert "photo_links" not in prompts[3]


@pytest.mark.parametrize(
    "invalid",
    [
        [{"name": "note.txt", "data": "xx!!"}],
        [{"name": "note.txt", "data": "AB=="}],
        [{"name": "note.txt", "data": ""}],
        [{"name": "note.txt", "data": "private text"}],
        [{"name": "note.txt", "data": "YQ==", "path": "private text"}],
        [upload("../file.txt", b"a")],
        [upload("bad\\file.txt", b"a")],
        [upload("bad\r\nname.txt", b"a")],
        [upload("spoof\u202e.txt", b"a")],
        [upload("bad.png", b"not an image")],
        [upload("bad.pdf", b"%PDF-invalid")],
        [upload("bad.txt", b"\xff")],
        [upload("other.bin", b"data")],
        [upload("test.txt", b"x")] * uploads.MAX_COUNT,
    ],
)
def test_invalid_uploads_do_not_echo_data_or_leave_files(tmp_path, invalid, fake_model):
    model = Mock()
    fake_model(model)
    with client(tmp_path) as c:
        data = {
            "question": "Private prompt",
            "uploads": [upload("first.txt", b"private text"), *invalid],
        }
        error = c.post("/v1/chat", json=data)
        model.assert_not_called()
        assert error.status_code == 422
        assert "private" not in error.text.lower()
        assert data["uploads"][0]["data"] not in error.text
        assert not (tmp_path / "workspace").exists() and not (tmp_path / "files").exists()
        assert not c.get("/v1/threads").json()


def test_decoded_byte_limit_is_combined(tmp_path, fake_model):
    assert uploads.MAX_COUNT == 24
    assert uploads.MAX_BYTES == 100 * 1024**2

    async def model(*args, **kwargs):
        yield {"type": "delta", "text": "Done"}

    fake_model(model)
    with client(tmp_path) as c:
        files = [upload("large.txt", b"x" * (uploads.MAX_BYTES - 23))]
        files.extend(upload(f"{i}.txt", b"x") for i in range(23))
        result = ask(c, files)[-1]
        assert result["type"] == "done" and len(result["uploads"]) == 24
        info, _ = agent.inspect(tmp_path, result["uploads"][0]["path"], page=3000)
        assert info["text"] == "x" * 18000
        files[-1] = upload("second.txt", b"xx")
        assert c.post("/v1/chat", json={"question": "Review", "uploads": files}).status_code == 413


@pytest.mark.parametrize("fail_save", [True, False])
def test_failed_turn_rolls_back_uploaded_files(tmp_path, monkeypatch, fail_save, fake_model):
    async def model(*args, **kwargs):
        yield {"type": "delta", "text": "Started"}
        raise ValueError("private failure")

    def fail(*args):
        raise OSError("private failure")

    if fail_save:
        monkeypatch.setattr(agent, "snapshot", fail)
    fake_model(model)
    with client(tmp_path) as c:
        result = ask(c, [upload("file.txt", b"test")])[-1]
        assert result["type"] == "error" and "private" not in str(result)
        for folder in ["files", "workspace"]:
            assert not list((tmp_path / folder).glob("*"))


async def test_cancel_regular_chat_after_upload(tmp_path, fake_model):
    started = asyncio.Event()
    turn = str(uuid4())

    async def model(*args, **kwargs):
        started.set()
        await asyncio.Event().wait()
        yield {"type": "delta", "text": "Never"}

    fake_model(model)
    app = api.make_app(tmp_path, KEY)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url="http://test", headers=HEADERS
    ) as c:
        data = {"question": "Test", "turn": turn, "uploads": [upload("file.txt", b"test")]}
        answer = asyncio.create_task(c.post("/v1/chat", json=data))
        await asyncio.wait_for(started.wait(), 3)
        assert (await c.delete(f"/v1/turns/{turn}/generation")).status_code == 204
        await answer
        for folder in ["files", "workspace"]:
            assert not list((tmp_path / folder).glob("*"))


async def test_studio_receives_rendered_pdf_page(monkeypatch):
    reader = uploads.Reader([("example.pdf", photo("PDF"))], [{"path": "0/example.pdf"}])
    seen = []

    async def respond(request):
        payload = json.loads(request.content)
        if payload["messages"][-1]["role"] == "user" and "images" in payload["messages"][-1]:
            seen.extend(payload["messages"][-1]["images"])
            message = {"content": "Read"}
        else:
            fn = {"name": "inspect_file", "arguments": {"path": "0/example.pdf"}}
            message = {"tool_calls": [{"function": fn}]}
        return httpx.Response(
            200, json={"message": message, "done": True, "prompt_eval_count": 1, "eval_count": 1}
        )

    client_type = httpx.AsyncClient
    monkeypatch.setattr(studio, "STUDIO", "https://studio.example")
    monkeypatch.setattr(
        httpx,
        "AsyncClient",
        lambda **kwargs: client_type(transport=httpx.MockTransport(respond), **kwargs),
    )
    async with asyncio.timeout(3):
        events = [event async for event in studio.stream("Read", assistant=reader)]
    assert events[-1]["text"] == "Read"
    [image] = seen
    assert Image.open(io.BytesIO(base64.b64decode(image))).format == "JPEG"


async def test_codex_receives_rendered_upload(monkeypatch):
    from contextlib import asynccontextmanager

    reader = uploads.Reader([("example.png", photo("PNG"))], [{"path": "0/example.png"}])
    seen = []
    delivered = asyncio.Event()

    @asynccontextmanager
    async def scripted():
        async def rpc(number, method, params):
            assert method == "thread/start"
            assert [t["name"] for t in params["dynamicTools"]] == ["inspect_file"]
            assert "Only the current uploads" in params["developerInstructions"]
            return {"model": "sample", "thread": {"id": "thread"}}

        async def send(packet):
            if "result" in packet:
                seen.extend(packet["result"]["contentItems"])
                delivered.set()

        async def events():
            yield {
                "id": "call",
                "method": "item/tool/call",
                "params": {"tool": "inspect_file", "arguments": {"path": "0/example.png"}},
            }
            await delivered.wait()
            yield {"method": "turn/completed", "params": {"turn": {"status": "completed"}}}

        yield ".", rpc, send, events

    async def catalogue(rpc):
        return [{"id": "sample", "standard": "medium"}]

    monkeypatch.setattr(codex, "app_server", scripted)
    monkeypatch.setattr(codex, "catalogue", catalogue)
    async with asyncio.timeout(3):
        async for _ in codex.stream("Read", "sample", assistant=reader):
            pass
    text, image = seen
    assert text["type"] == "inputText"
    assert image["type"] == "inputImage"
    assert image["imageUrl"].startswith("data:image/jpeg;base64,")
    data = base64.b64decode(image["imageUrl"].split(",")[1])
    assert Image.open(io.BytesIO(data)).size == (70, 45)
