"""Authenticated Studio read-aloud relay. Do not persist audio or return model diagnostics."""

import base64
from http import HTTPStatus
from typing import Literal

import httpx
from fastapi import HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, StrictBool, TypeAdapter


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
    @app.post("/v1/voice/speak")
    async def speak(request: Request):
        payload = bytearray()
        async for chunk in request.stream():
            payload.extend(chunk)
            if len(payload) > 5000:
                raise HTTPException(HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
        try:
            data = SPEECH.validate_json(payload)
        except ValueError:
            raise HTTPException(HTTPStatus.UNPROCESSABLE_ENTITY, "Invalid voice input.") from None
        try:
            token = (home / "voice.token").read_text().strip()
            if len(token) < 32 or not token.isascii():
                raise ValueError
        except (OSError, ValueError):
            raise HTTPException(
                HTTPStatus.SERVICE_UNAVAILABLE, "Voice is not configured."
            ) from None
        try:
            async with httpx.AsyncClient(timeout=60, trust_env=False) as client:
                response = await client.post(
                    "http://127.0.0.1:18749/speak",
                    headers={"Authorization": "Bearer " + token},
                    json=data.model_dump(),
                )
            response.raise_for_status()
            wav = response.json()["wav"]
            if not isinstance(wav, str) or not base64.b64decode(wav, validate=True).startswith(
                b"RIFF"
            ):
                raise ValueError
            return {"wav": wav}
        except (httpx.HTTPError, KeyError, TypeError, ValueError):
            raise HTTPException(
                HTTPStatus.BAD_GATEWAY, "Studio could not read this aloud."
            ) from None
