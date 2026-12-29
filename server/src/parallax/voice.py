"""Authenticated Studio voice relay. Do not persist audio or return model diagnostics."""

import base64
import json
from typing import Literal

import httpx
from fastapi import HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, StrictBool, TypeAdapter


class Audio(BaseModel):
    model_config = ConfigDict(extra="forbid")
    pcm: str = Field(min_length=4268, max_length=1_280_000)


class Line(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    text: str = Field(min_length=1, max_length=300)


class Qwen(Line):
    voice: Literal["vivian", "serena", "sohee", "ryan"]
    tone: Literal["warm", "bright", "natural"]
    language: Literal["English", "French", "Spanish"]


class Voxtral(Line):
    voice: Literal[
        "casual_female", "cheerful_female", "neutral_female", "casual_male", "neutral_male"
    ]
    match_language: StrictBool
    language: Literal[
        "English",
        "French",
        "Spanish",
        "German",
        "Italian",
        "Portuguese",
        "Dutch",
        "Hindi",
        "Arabic",
    ]


SPEECH = TypeAdapter(Qwen | Voxtral)


def install(app, home):
    @app.post("/v1/voice/{action}")
    async def voice(action: Literal["speak", "listen"], request: Request):
        payload = bytearray()
        async for chunk in request.stream():
            payload.extend(chunk)
            if len(payload) > (1_400_000 if action == "listen" else 5000):
                raise HTTPException(413)
        try:
            data = (
                Audio.model_validate_json(payload)
                if action == "listen"
                else SPEECH.validate_json(payload)
            )
            if isinstance(data, Audio):
                n = len(base64.b64decode(data.pcm, validate=True))
                if n % 2 or not 3200 <= n <= 960000:
                    raise ValueError
        except ValueError:
            raise HTTPException(422, "Invalid voice input.") from None
        try:
            token = (home / "voice.token").read_text().strip()
            if len(token) < 32 or not token.isascii():
                raise ValueError
        except (OSError, ValueError):
            raise HTTPException(503, "Voice is not configured.") from None
        try:
            async with httpx.AsyncClient(timeout=60, trust_env=False) as client:
                response = await client.post(
                    "http://127.0.0.1:18749/" + action,
                    headers={"Authorization": "Bearer " + token},
                    json=data.model_dump(),
                )
            response.raise_for_status()
            field = "wav" if action == "speak" else "text"
            value = json.loads(response.content)[field]
            if not isinstance(value, str):
                raise TypeError
            if field == "wav" and not base64.b64decode(value, validate=True).startswith(b"RIFF"):
                raise ValueError
            return {field: value}
        except (httpx.HTTPError, KeyError, TypeError, ValueError):
            raise HTTPException(502, "Studio could not process this turn.") from None
