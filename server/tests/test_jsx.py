import pytest

from parallax import jsx


async def test_compiler_accepts_fenced_jsx_and_validates_tags():
    source = "function Answer(){return <Col><Text>Example</Text></Col>}"
    body, script = await jsx.compile_answer("```jsx\n" + source + "\n```")
    assert body == source
    assert "h(Col," in script
    with pytest.raises(ValueError):
        await jsx.compile_answer("function Answer(){return <Col><Unknown/></Col>}")
    with pytest.raises(ValueError):
        await jsx.compile_answer("function Answer(){ <Col> }")
