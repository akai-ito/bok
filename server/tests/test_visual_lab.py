import pytest
from fastapi.testclient import TestClient

from parallax import visual_lab as lab
from parallax.api import make_app

URL = "/v1/visual-lab"
HEADERS = {"Authorization": "Bearer " + "a" * 38}
JSX = "function Answer(){const [v,s]=useState(4);return <Col><Text>{v}</Text></Col>}"
OPEN = 'root = Col([Checkbox($packed, "Camera")])\n$packed = false'


def test_pair_uses_same_question_and_independent_state(tmp_path, monkeypatch):
    seen = []

    async def fake(q, model):
        seen.append((q, model))
        return OPEN if q.kind == "openui" else JSX

    monkeypatch.setattr(lab, "generate", fake)
    with TestClient(make_app(tmp_path, "a" * 38)) as client:
        for kind, values in [("openui", '{"$packed":true}'), ("jsx", "[4]")]:
            data = {
                "kind": kind,
                "provider": "codex",
                "prompt": "What remains?",
                "prior": "before",
                "values": values,
            }
            assert client.post(URL, json=data).status_code == 401
            response = client.post(URL, json=data, headers=HEADERS)
            assert response.status_code == 200
            assert bool(response.json()["script"]) == (kind == "jsx")
            assert values in lab.instructions(seen[-1][0]).replace("\\", "")
        assert len(seen) == 2 and seen[0][1] == seen[1][1]
        assert seen[0][0].prompt == seen[1][0].prompt
        assert client.post(URL, json={**data, "prompt": " "}, headers=HEADERS).status_code == 422
        assert (
            client.post(URL, json={**data, "provider": "auto"}, headers=HEADERS).status_code == 422
        )


@pytest.mark.parametrize(
    "code", ['root = Image("x")', 'root = Link("x")', 'root = Query("x")', "junk"]
)
async def test_no_external_actions(code):
    with pytest.raises(ValueError):
        await lab.compile_answer("openui", code)


async def test_jsx_is_only_compiled():
    body, script = await lab.compile_answer("jsx", "```jsx\n" + JSX + "\n```")
    assert body == JSX and "h(Col" in script
    with pytest.raises(ValueError):
        await lab.compile_answer("jsx", "function Answer(){ <Col> }")


def test_no_provider_fallback(tmp_path, monkeypatch):
    calls = []

    async def fail(q, model):
        calls.append(model)
        raise lab.engine.ModelError("sensitive detail")

    monkeypatch.setattr(lab, "generate", fail)
    with TestClient(make_app(tmp_path, "a" * 38)) as client:
        response = client.post(
            URL, json={"kind": "jsx", "provider": "studio", "prompt": "Hi"}, headers=HEADERS
        )
        assert response.status_code == 502
        assert "sensitive" not in response.text
        assert calls == [lab.LOCAL]
