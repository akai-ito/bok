"""Loopback-only read-aloud service. Run inside the Studio voice environment."""

import base64
import gc
import io
import json
import os
import secrets
import time
import wave
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"

import mlx.core as mx
import numpy as np
from mlx_audio.tts.utils import load_model as load_voice

TONES = {
    "warm": "Speak in English in a warm, gentle, reassuring conversational tone. A quiet smile, like talking with a close friend. Clear and natural.",
    "bright": "Speak in English in a bright, cheerful and playful conversational voice. Sound delighted to share a good idea with a close friend, with a smile and a little lift at the end.",
    "natural": "Speak in English in a natural, relaxed and matter-of-fact conversational voice, with clear diction.",
}
SPEAKERS = {"vivian", "serena", "sohee", "ryan"}
VOXTRAL = {
    "casual_female",
    "cheerful_female",
    "neutral_female",
    "casual_male",
    "neutral_male",
}
LANGUAGES = {
    "English": "en",
    "French": "fr",
    "Spanish": "es",
    "German": "de",
    "Italian": "it",
    "Portuguese": "pt",
    "Dutch": "nl",
    "Hindi": "hi",
    "Arabic": "ar",
}
NAMES = {
    "voxtral": "Voxtral-4B-TTS-2603-mlx-bf16",
    "speak": "Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16",
}


def snapshot(purpose):
    cache = Path.home() / ".cache/huggingface/hub"
    folder = cache / ("models--mlx-community--" + NAMES[purpose])
    return str(folder / "snapshots" / (folder / "refs/main").read_text().strip())


def speaker(data):
    voice, language = data["voice"], data["language"]
    if voice in VOXTRAL and language in LANGUAGES and "tone" not in data:
        if data["match_language"] and language != "English":
            # The installed Arabic set has one male preset.
            gender = "male" if language == "Arabic" else voice.split("_")[1]
            voice = LANGUAGES[language] + "_" + gender
        return "voxtral", {"voice": voice}
    if (
        voice in SPEAKERS
        and language in ("English", "French", "Spanish")
        and "match_language" not in data
    ):
        instruction = TONES[data["tone"]].replace("in English", "in " + language)
        return "speak", {"voice": voice, "lang_code": language, "instruct": instruction}
    raise ValueError("Invalid voice")


class Models:
    """Keep only one speech synthesis model in memory."""

    current = model = None
    used = 0

    def clear(self):
        if self.model is not None:
            self.model = self.current = None
            gc.collect()
            mx.clear_cache()

    def open(self, purpose):
        if purpose != self.current:
            self.clear()
            self.model = load_voice(snapshot(purpose))
            self.current = purpose
        self.used = time.monotonic()
        return self.model

    def speak(self, data):
        text = data["text"].strip()
        if not 0 < len(text) <= 300:
            raise ValueError
        purpose, options = speaker(data)
        model = self.open(purpose)
        chunks = []
        for part in model.generate(
            text=text,
            **options,
            stream=True,
            streaming_interval=0.32,
            max_tokens=650,
        ):
            if part.audio is not None:
                chunks.append(np.array(part.audio, dtype="float32").flatten())
                rate = part.sample_rate
        x = np.concatenate(chunks)
        if not np.isfinite(x).all() or np.max(np.abs(x)) < 0.004 or len(x) > 50 * rate:
            raise ValueError
        x = x * (0.82 / np.max(np.abs(x)))
        buf = io.BytesIO()
        with wave.open(buf, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(rate)
            w.writeframes((x * 32767).astype("<i2").tobytes())
        return {"wav": base64.b64encode(buf.getvalue()).decode()}


class Voice(BaseHTTPRequestHandler):
    timeout = 8

    def log_message(self, *args):
        pass

    def do_POST(self):
        if not secrets.compare_digest(
            self.headers.get("authorization", "").encode(), self.server.secret
        ):
            return self.send_error(HTTPStatus.UNAUTHORIZED)
        if self.path != "/speak":
            return self.send_error(HTTPStatus.NOT_FOUND)
        try:
            size = int(self.headers.get("content-length", "0"))
            if not 0 < size <= 5000:
                return self.send_error(HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
            obj = json.loads(self.rfile.read(size))
            body = json.dumps(self.server.models.speak(obj)).encode()
        except Exception:  # noqa: BLE001 - keep model traces out of HTTP errors
            return self.send_error(HTTPStatus.BAD_GATEWAY)
        self.send_response(HTTPStatus.OK)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    key = Path("voice.token").read_bytes().strip()
    if len(key) < 32:
        raise SystemExit("A private voice key is required")
    with HTTPServer(("127.0.0.1", 18749), Voice) as server:
        server.secret = b"Bearer " + key
        server.timeout = 10
        server.models = Models()
        mx.set_cache_limit(128 * 1024 * 1024)
        while True:
            server.handle_request()
            if time.monotonic() - server.models.used > 150:
                server.models.clear()
