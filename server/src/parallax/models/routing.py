"""Model settings and routing for explicit automatic selection."""

import os
from collections.abc import AsyncIterator, Sequence
from contextlib import asynccontextmanager

import httpx

from . import metrics, studio
from .errors import ModelTimeout, ModelUnavailable, RejectedResponse
from .types import Model, Provider, Task

DECIDER = os.getenv("PARALLAX_DECIDER", "pplx-decider-flash:4b")
MIN_STUDIO_CONFIDENCE = 0.8
DECISION_TIMEOUT_SECONDS = 30
CRITERIA = {
    "studio": "Simple rewriting, formatting, extraction or summarization entirely from supplied text",
    "codex": "Conversation, reasoning, charts, advice, analysis, internet searches or current facts",
}


def recent_context(previous):
    """Bound how much a short follow-up adds to the Studio routing decision."""
    recent = []
    for turn in previous[-3:]:
        # Preserve the end of each answer, where offers and questions usually live.
        q, a = turn["question"].strip(), turn["answer"].strip()
        item = {"user": q if len(q) <= 220 else q[:88] + " … " + q[-128:], "assistant": a[-360:]}
        recent.append(item)
    return recent


def decision_state(request, recent):
    if not recent:
        return {"request": request}
    return {"recent conversation (context only, oldest first)": recent, "current request": request}


@asynccontextmanager
async def decision(
    *, task: Task, state: dict, questions: dict[str, dict[str, str]]
) -> AsyncIterator[dict]:
    """One Studio choice request. Keep answer validation inside the measured attempt."""
    payload = {
        "model": DECIDER,
        "state": state,
        "questions": {
            key: {"type": "choice", "criteria": choices} for key, choices in questions.items()
        },
    }
    with (
        metrics.request(task=task, provider=Provider.DECIDER, model=DECIDER) as request,
        request.attempt() as attempt,
    ):
        if not studio.STUDIO:
            raise ModelUnavailable("Configure the Studio endpoint first.")
        try:
            async with httpx.AsyncClient(timeout=DECISION_TIMEOUT_SECONDS) as client:
                response = await client.post(studio.STUDIO + "/v1/systemone", json=payload)
                response.raise_for_status()
        except httpx.TimeoutException as exc:
            raise ModelTimeout("The Studio decision timed out.") from exc
        except (OSError, httpx.HTTPError) as exc:
            raise ModelUnavailable("Could not reach the Studio decider.") from exc
        try:
            data = response.json()
            attempt.usage(
                {
                    "input": data["usage"]["input_tokens"],
                    "output": data["usage"]["output_tokens"],
                    "cached": data.get("prompt_eval_cached_count", 0),
                }
            )
            yield data["answers"]
        except (KeyError, TypeError, ValueError) as exc:
            raise RejectedResponse() from exc


DEFAULT_MODEL = os.getenv("PARALLAX_MODEL", "gpt-6.1-terra")
PURPOSES = ("chat", "mail", "discovery")


def defaults(db):
    saved = db.model_preferences()
    return {task: saved.get(task, DEFAULT_MODEL) for task in PURPOSES}


def selected(provider: str, hosted_model: str, *, effort: str | None = None) -> Model:
    if provider == Provider.STUDIO:
        return Model.studio(reasoning=effort, lookup_model=hosted_model)
    return Model(provider=Provider(provider), name=hosted_model, reasoning=effort)


async def route(query: str, recent: Sequence[dict]) -> tuple[str, float]:
    async with decision(
        task=Task.ROUTING, state=decision_state(query, recent), questions={"mode": CRITERIA}
    ) as answers:
        choice = answers["mode"]["choice"]
        confidence = answers["mode"]["confidence"]
        if choice not in CRITERIA or not 0 <= confidence <= 1:
            raise RejectedResponse()
        if choice == "studio" and confidence < MIN_STUDIO_CONFIDENCE:
            choice = "codex"
        return choice, confidence
