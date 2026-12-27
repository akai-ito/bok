"""Server-owned routing, usage and opt-in model selection."""

import asyncio
import json
import os
from time import monotonic

import httpx
from prometheus_client import CollectorRegistry, Counter, Histogram

from .engine import INSTRUCTIONS, ModelError, codex

registry = CollectorRegistry()
calls = Counter(
    "parallax_requests", "Completed model calls", ("engine", "result"), registry=registry
)
tokens = Counter("parallax_tokens", "Model token reports", ("engine", "kind"), registry=registry)
elapsed = Histogram("parallax_seconds", "Time per model call", ("engine",), registry=registry)
first = Histogram(
    "parallax_first_text_seconds", "Time to first visible text", ("engine",), registry=registry
)
costs = Counter(
    "parallax_estimated_dollars",
    "Estimated charges at configured rates",
    ("engine",),
    registry=registry,
)

DECIDER = os.getenv("PARALLAX_DECIDER", "pplx-decider-flash:4b")
LOCAL = os.getenv("PARALLAX_LOCAL", "qwen4:35b-a3b-nvfp4")
STUDIO = os.getenv("PARALLAX_STUDIO", "").rstrip("/")
CRITERIA = {
    "studio": "Simple rewriting, formatting, extraction or summarization entirely from supplied text",
    "codex": "Conversation, reasoning, charts, advice, analysis, internet searches or current facts",
}


def record(label, usage):
    for key in ("input", "output", "cached"):
        tokens.labels(label, key).inc(usage.get(key, 0))
    pricing = "codex" if label == "web" else label
    rates = os.getenv("PARALLAX_" + pricing.upper() + "_USD_PER_MILLION")
    if not rates:
        return None
    inp, cached, out = map(float, rates.split(","))
    hit = usage.get("cached", 0)
    cost = (max(0, usage["input"] - hit) * inp + hit * cached + usage["output"] * out) / 1e6
    costs.labels(label).inc(cost)
    return cost


async def decision(request):
    payload = {
        "model": DECIDER,
        "state": {"request": request},
        "questions": {"mode": {"type": "choice", "criteria": CRITERIA}},
    }
    async with httpx.AsyncClient(timeout=30) as client:
        r = await client.post(STUDIO + "/v1/systemone", json=payload)
        r.raise_for_status()
        data = r.json()
    answer = data["answers"]["mode"]
    choice = answer["choice"]
    if choice not in CRITERIA:
        raise ModelError("Unknown decision.")
    if choice == "studio" and answer["confidence"] < 0.8:
        choice = "codex"
    return (
        choice,
        answer["confidence"],
        {
            "input": data["usage"]["input_tokens"],
            "output": data["usage"]["output_tokens"],
            "cached": data.get("prompt_eval_cached_count", 0),
        },
    )


async def local(prompt):
    payload = {
        "model": LOCAL,
        "messages": [
            {"role": "system", "content": INSTRUCTIONS},
            {"role": "user", "content": prompt},
        ],
        "stream": True,
        "think": False,
    }
    async with (
        httpx.AsyncClient(timeout=150) as client,
        client.stream("POST", STUDIO + "/api/chat", json=payload) as response,
    ):
        response.raise_for_status()
        yield {"type": "model", "label": LOCAL}
        async for line in response.aiter_lines():
            if not line:
                continue
            data = json.loads(line)
            if "error" in data:
                raise ModelError("Studio generation failed.")
            if text := data.get("message", {}).get("content"):
                yield {"type": "delta", "text": text}
            if data.get("done"):
                yield {
                    "type": "usage",
                    "input": data["prompt_eval_count"],
                    "output": data["eval_count"],
                    "cached": 0,
                }
                return
    raise ModelError("Studio stream ended early.")


DEFAULT_MODEL = os.getenv("PARALLAX_MODEL", "gpt-6.1-terra")
PURPOSES = ("chat", "mail", "discovery")


def defaults(db):
    saved = db.model_preferences()
    return {task: saved.get(task, DEFAULT_MODEL) for task in PURPOSES}


async def run(mode, query, prompt, *, model, search, effort=None, shell=False):
    if mode in ("auto", "studio") and not STUDIO:
        raise ModelError("Configure the Studio endpoint first.")
    if mode == "auto":
        yield {"type": "tool", "label": "Choosing a model", "ref": "route", "state": "started"}
        start = monotonic()
        try:
            mode, confidence, usage = await decision(query)
            usage["cost"] = record("decider", usage)
            calls.labels("decider", "success").inc()
        except asyncio.CancelledError:
            calls.labels("decider", "cancelled").inc()
            raise
        except Exception:
            calls.labels("decider", "error").inc()
            raise
        finally:
            elapsed.labels("decider").observe(monotonic() - start)
        yield {
            "type": "tool",
            "engine": mode,
            "label": f"Route · {mode.title()}",
            "ref": "route",
            "state": "finished",
            "confidence": confidence,
            "usage": usage,
        }
    label = mode
    generator = (
        local(prompt)
        if label == "studio"
        else codex(
            prompt, model, search=search, effort=effort, **({"shell": True} if shell else {})
        )
    )
    start = monotonic()
    waiting = True
    result = "cancelled"
    try:
        async for event in generator:
            if event["type"] == "tool" and event.get("label") == "Web search":
                label = "web"
            if event["type"] == "delta" and waiting:
                first.labels(label).observe(monotonic() - start)
                waiting = False
            if event["type"] == "usage":
                event["cost"] = record(label, event)
            yield event
        if waiting:
            raise ModelError("No text received from the model.")
        result = "success"
    except Exception:
        result = "error"
        raise
    finally:
        await generator.aclose()
        elapsed.labels(label).observe(monotonic() - start)
        calls.labels(label, result).inc()
