"""One bounded execution path for final answers and live model events."""

import asyncio
import json
from collections.abc import AsyncIterator, Callable, Sequence
from contextlib import aclosing
from typing import Any, TypedDict, Unpack, overload

import httpx
from pydantic import BaseModel, ValidationError

from parallax.prompts import sections

from . import codex, metrics, preferences, routing, studio
from .errors import ModelError, ModelTimeout, ModelUnavailable, Reason, RejectedResponse
from .types import Event, Evidence, Model, Provider, Task


async def _provider_events(
    *,
    model: Model,
    input: str,
    instructions: str | None,
    base_instructions: str | None,
    query: str,
    recent: Sequence[dict],
    web_search: bool,
    tools,
    steering,
    structured: bool,
    schema: dict | None,
    codex_web_instructions: str = "",
) -> AsyncIterator[dict]:
    """Adapters emit private accounting events alongside the public stream."""
    automatic = model.provider == Provider.AUTO
    provider, effort = model.provider, model.reasoning
    if automatic:
        if not studio.STUDIO:
            raise ModelUnavailable("Configure the Studio endpoint first.")
        route = {"type": "tool", "ref": "route"}
        yield dict(route, label="Choosing a model", state="started")
        choice, confidence = await routing.route(
            query, recent, timeout_seconds=model.routing_timeout_seconds
        )
        provider = Provider(choice)
        yield dict(
            route,
            label=f"Route · {choice.title()}",
            state="finished",
            engine=choice,
            confidence=confidence,
        )
    if provider == Provider.STUDIO:
        lookup = None
        if (
            web_search
            and not automatic
            and hasattr(tools, "public_topics")
            and not tools.background
            and not tools.draft
        ):
            from parallax.public_search import Lookup

            public = preferences.resolve(tools.db, Task.PUBLIC_LOOKUP)
            lookup = Lookup(
                public.model,
                query,
                tools.public_topics,
                reasoning=public.reasoning,
                timeout_seconds=public.timeout_seconds,
            )
        source = studio.stream(
            input,
            "off" if automatic else effort,
            structured=structured,
            lookup=lookup,
            assistant=tools,
            steering=steering,
            instructions=instructions,
            base_instructions=base_instructions,
            schema=schema,
        )
    elif provider == Provider.CODEX:
        if web_search and codex_web_instructions:
            instructions = sections(instructions, codex_web_instructions)
        source = codex.stream(
            input,
            model.name,
            search=web_search,
            effort=effort,
            assistant=tools,
            steering=steering,
            instructions=instructions,
            base_instructions=base_instructions,
            schema=schema,
        )
    else:
        raise ValueError("Choose a text model.")
    async with aclosing(source):
        async for event in source:
            yield event


async def _events(attempt: metrics.Attempt, *, model: Model, **options) -> AsyncIterator[Event]:
    provider = model.provider
    has_text = False
    try:
        async with aclosing(_provider_events(model=model, **options)) as source:
            async for event in source:
                if event["type"] == "usage":
                    attempt.usage(event)
                    continue
                if event["type"] == "tool" and event.get("ref") == "route" and event.get("engine"):
                    provider = Provider(event["engine"])
                elif event["type"] == "model":
                    # Only a confirmed provider label may become a metric.
                    attempt.select(provider=provider, model=event["label"])
                elif event["type"] == "revision":
                    has_text = False
                elif event["type"] == "delta" and event["text"]:
                    attempt.first_output()
                    has_text = True
                yield event
    except (TimeoutError, httpx.TimeoutException) as exc:
        raise ModelTimeout("The model took too long to respond.") from exc
    except (OSError, httpx.HTTPError) as exc:
        raise ModelUnavailable("Could not reach the selected model.") from exc
    except json.JSONDecodeError as exc:
        raise ModelError("The provider returned an invalid message.") from exc
    if not has_text:
        raise RejectedResponse()


def _request(task: Task, model: Model, web_search: bool, timeout_seconds: float):
    if not isinstance(task, Task):
        raise TypeError("Use a Task identifier.")
    if timeout_seconds <= 0:
        raise ValueError("A positive timeout is required.")
    return metrics.request(task=task, provider=model.provider, model=None, web_search=web_search)


async def stream(
    *,
    task: Task,
    input: str,
    model: Model | None = None,
    instructions: str | None = None,
    base_instructions: str | None = None,
    web_search: bool = False,
    codex_web_instructions: str = "",
    tools=None,
    timeout_seconds: float = 120,
    query: str = "",
    recent: Sequence[dict] = (),
    steering=None,
    structured: bool = False,
) -> AsyncIterator[Event]:
    """Stream once. A consumer may already have displayed text or executed an action."""
    selected = model or Model.codex(routing.DEFAULT_MODEL)
    with (
        _request(task, selected, web_search, timeout_seconds) as request,
        request.attempt() as attempt,
    ):
        source = _events(
            attempt,
            model=selected,
            input=input,
            instructions=instructions,
            base_instructions=base_instructions,
            query=query,
            recent=recent,
            web_search=web_search,
            codex_web_instructions=codex_web_instructions,
            tools=tools,
            steering=steering,
            structured=structured,
            schema=None,
        )
        try:
            async with asyncio.timeout(timeout_seconds), aclosing(source):
                async for event in source:
                    yield event
        except TimeoutError as exc:
            raise ModelTimeout("The model took too long to respond.") from exc


async def _collect(events: AsyncIterator[Event]) -> tuple[str, Evidence]:
    chunks = []
    evidence = Evidence()
    async for event in events:
        if event["type"] == "revision":
            chunks.clear()
        elif event["type"] == "delta":
            chunks.append(event["text"])
        elif (
            event["type"] == "tool"
            and event["label"] == "Web search"
            and event["state"] == "finished"
            and not event.get("failed")
        ):
            evidence.searched = True
            evidence.links.extend(event.get("links", []))
    return "".join(chunks), evidence


def _decode(text, evidence, response_type, parse):
    if not text.strip():
        raise RejectedResponse()
    if response_type is str and parse is None:
        return text
    raw = text.strip().removeprefix("```json").removesuffix("```").strip()
    if parse:
        return parse(raw, evidence)
    try:
        return response_type.model_validate_json(raw)
    except ValidationError as exc:
        reason = (
            Reason.INVALID_JSON
            if exc.errors()[0]["type"] == "json_invalid"
            else Reason.INVALID_OUTPUT
        )
        raise RejectedResponse(reason) from exc


class _GenerationOptions(TypedDict, total=False):
    model: Model | None
    instructions: str | None
    base_instructions: str | None
    web_search: bool
    tools: Any
    timeout_seconds: float
    max_attempts: int
    query: str
    structured: bool


@overload
async def generate[T: BaseModel](
    *,
    task: Task,
    input: str,
    response_type: type[T],
    validate: Callable[[T], None] | None = None,
    **options: Unpack[_GenerationOptions],
) -> T: ...


@overload
async def generate[T](
    *,
    task: Task,
    input: str,
    parse: Callable[[str, Evidence], T],
    validate: Callable[[T], None] | None = None,
    **options: Unpack[_GenerationOptions],
) -> T: ...


@overload
async def generate(
    *,
    task: Task,
    input: str,
    response_type: type[str] = str,
    validate: Callable[[str], None] | None = None,
    **options: Unpack[_GenerationOptions],
) -> str: ...


async def generate(
    *,
    task: Task,
    input: str,
    model: Model | None = None,
    instructions: str | None = None,
    base_instructions: str | None = None,
    response_type: type = str,
    validate: Callable | None = None,
    web_search: bool = False,
    tools=None,
    timeout_seconds: float = 120,
    max_attempts: int = 1,
    parse: Callable | None = None,
    query: str = "",
    structured: bool = False,
):
    """Return one validated answer. Only rejected, tool-free output can be retried."""
    if max_attempts < 1 or (max_attempts > 1 and tools is not None):
        raise ValueError("Use one attempt when tools are enabled, and at least one otherwise.")
    if parse and response_type is not str:
        raise ValueError("Use either a response schema or a custom parser.")
    schema = None if response_type is str else response_type.model_json_schema()
    selected = model or Model.codex(routing.DEFAULT_MODEL)
    with _request(task, selected, web_search, timeout_seconds) as request:
        for number in range(1, max_attempts + 1):
            try:
                with request.attempt() as attempt:
                    events = _events(
                        attempt,
                        model=selected,
                        input=input,
                        instructions=instructions,
                        base_instructions=base_instructions,
                        query=query,
                        recent=(),
                        web_search=web_search,
                        tools=tools,
                        steering=None,
                        structured=structured,
                        schema=schema,
                    )
                    async with asyncio.timeout(timeout_seconds), aclosing(events):
                        text, evidence = await _collect(events)
                    result = _decode(text, evidence, response_type, parse)
                    if validate:
                        validate(result)
                    return result
            except RejectedResponse:
                if number == max_attempts:
                    raise
            except TimeoutError as exc:
                raise ModelTimeout("The model took too long to respond.") from exc
