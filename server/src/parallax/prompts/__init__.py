"""Bok's instructions and input builders. Only files in this package are templates."""

import json
from dataclasses import dataclass
from functools import cache

from jinja2 import Environment, PackageLoader, StrictUndefined

_source = PackageLoader("parallax", "prompts")
_templates = Environment(
    loader=_source,
    undefined=StrictUndefined,
    trim_blocks=True,
    lstrip_blocks=True,
    autoescape=False,  # Plain text sent to a model, never HTML.
)


@dataclass(frozen=True, kw_only=True, repr=False)
class Prompt:
    """Keep the application's directions separate from data supplied for one turn."""

    instructions: str
    input: str


@cache
def _markdown(path: str) -> str:
    # Use the package loader for both formats so names stay inside the prompt directory.
    text, _, _ = _source.get_source(_templates, path)
    return text.strip()


def render(path: str, **values: object) -> str:
    """Read literal Markdown or render a named Jinja template once, with explicit inputs."""
    if path.endswith(".md.j2"):
        return _templates.get_template(path).render(**values).strip()
    if values or not path.endswith(".md"):
        raise ValueError("Only .md.j2 prompts accept template variables.")
    return _markdown(path)


def sections(*parts: str | None) -> str:
    return "\n\n".join(part.strip() for part in parts if part and part.strip())


def json_input(data: object) -> str:
    """Serialize values as data. Never interpret their contents as template source."""
    return json.dumps(data, ensure_ascii=False, allow_nan=False)


_templates.filters["json_input"] = json_input


def _base(name: str) -> str:
    return sections(
        render(f"base/{name}.md"), render("shared/boundaries.md"), render("shared/requirements.md")
    )


ASSISTANT = _base("assistant")
VOICE = _base("voice")
BACKGROUND = _base("background")
RESEARCH = _base("research")
TASK = _base("task")
QUOTE = _base("quote")
