"""Studio model discovery and isolated Codex provider configuration."""

import json
import os
from pathlib import Path

import httpx

from .errors import ModelError, ModelUnavailable

PROVIDER = "bok_studio"
LOCAL = os.getenv("PARALLAX_LOCAL", "qwen4:35b-a3b-nvfp4")
STUDIO = os.getenv("PARALLAX_STUDIO", "").rstrip("/")


def studio_choice(info):
    thinking = info.get("thinking") or {}

    def level(value):
        if isinstance(value, bool):
            return "on" if value else "off"
        return value

    levels = list(
        dict.fromkeys(level(v) for v in thinking.get("values", []) if isinstance(v, (str, bool)))
    )
    standard = level(thinking.get("default"))
    if levels and standard not in levels:
        raise ModelError("Studio reported inconsistent reasoning settings.")
    return {"id": LOCAL, "name": LOCAL, "standard": standard or "", "efforts": levels}


async def studio_model():
    if not STUDIO:
        raise ModelError("Configure the Studio endpoint first.")
    async with httpx.AsyncClient(timeout=8) as client:
        response = await client.post(STUDIO + "/api/show", json={"model": LOCAL})
        response.raise_for_status()
        return studio_choice(response.json())


def configure(directory, env):
    """A Studio child cannot inherit the signed-in Codex profile or its providers."""
    if not STUDIO:
        raise ModelUnavailable("Configure the Studio endpoint first.")
    url = os.getenv("PARALLAX_STUDIO_V1", STUDIO + "/v1").rstrip("/")
    if not url:
        raise ModelUnavailable("Configure the Studio Responses endpoint first.")
    home = Path(directory) / "codex"
    home.mkdir(mode=0o700)
    env.update(HOME=directory, CODEX_HOME=str(home))
    (home / "config.toml").write_text(
        f"""model_provider = "{PROVIDER}"
model = {json.dumps(LOCAL)}
check_for_update_on_startup = false
web_search = "disabled"

[analytics]
enabled = false
[feedback]
enabled = false
[model_providers.{PROVIDER}]
name = "Bok Studio"
base_url = {json.dumps(url)}
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
request_max_retries = 0
stream_max_retries = 0
"""
    )


def reasoning(level):
    """Translate Ollama's switch to Responses reasoning effort."""
    return {"off": "none", "on": None}.get(level, level or None)
