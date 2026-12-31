"""Model telemetry for the HTTP server and background worker."""

import asyncio
import math
import os
import re
import secrets
from collections import Counter as Totals
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import StrEnum
from time import monotonic

from prometheus_client import (
    CollectorRegistry,
    Counter,
    Gauge,
    Histogram,
    start_http_server,
)

from parallax import monitoring

registry = CollectorRegistry()
_LABELS = ("task", "provider", "model", "web_search")
_SECONDS = (0.25, 0.5, 1, 2, 5, 10, 30, 60, 120, 300, 1200)


def _counter(name: str, help: str, *extra: str) -> Counter:
    return Counter("bok_model_" + name, help, (*_LABELS, *extra), registry=registry)


def _timing(name: str, help: str) -> Histogram:
    return Histogram("bok_model_" + name, help, _LABELS, buckets=_SECONDS, registry=registry)


_requests = _counter("requests", "Completed model requests", "outcome")
_attempts = _counter("attempts", "Attempts including rejected output", "outcome", "reason")
_tokens = _counter(
    "tokens", "Reported tokens, cached input is included in input", "outcome", "kind"
)
_cost = _counter("estimated_cost_usd", "Estimated cost at configured provider prices", "outcome")
_duration = _timing("request_duration_seconds", "Total request duration including retries")
_elapsed = _timing("attempt_duration_seconds", "Time spent per attempt")
_first = _timing("first_token_seconds", "Time to first output per attempt")
_count = Histogram(
    "bok_model_attempts_per_request",
    "Attempts required to finish a request",
    (*_LABELS, "outcome"),
    buckets=(1, 2, 3, 5),
    registry=registry,
)
_active = Gauge("bok_model_requests_in_progress", "Active requests", ("task",), registry=registry)

_REJECTIONS = {
    "invalid_json",
    "invalid_output",
    "rejected",
    "repeated_author",
    "repeated_passage",
    "overlong",
}
_models: set[str] = set()


def _identity(provider: str, model: str | None) -> dict[str, str]:
    # Only provider-confirmed identifiers belong here. Bound unexpected catalogue churn.
    if provider not in {"codex", "studio", "decider"}:
        return {"provider": "other", "model": "other"}
    if not model or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,63}", model):
        model = "other"
    elif model in _models or len(_models) < 16:
        _models.add(model)
    else:
        model = "other"
    return {"provider": str(provider), "model": model}


def _outcome(error: BaseException) -> tuple[str, str]:
    if isinstance(error, (asyncio.CancelledError, GeneratorExit)):
        return "cancelled", "cancelled"
    reason = str(getattr(error, "reason", ""))
    if isinstance(error, TimeoutError) or reason == "timeout":
        return "error", "timeout"
    if reason in _REJECTIONS:
        return "rejected", reason
    if reason in {"unavailable", "provider_error"}:
        return "error", reason
    return "error", "other"


def _estimate(provider: str, usage: Totals[str]) -> float | None:
    prices = os.getenv(f"PARALLAX_{provider.upper()}_USD_PER_MILLION")
    if not prices or not usage:
        return None
    try:
        standard, cached, output = map(float, prices.split(","))
        if not all(math.isfinite(p) and p >= 0 for p in (standard, cached, output)):
            raise ValueError
    except ValueError:
        monitoring.event("invalid_model_pricing", provider=provider)
        return None
    hits = min(usage["cached"], usage["input"])
    return ((usage["input"] - hits) * standard + hits * cached + usage["output"] * output) / 1e6


@dataclass
class Attempt:
    labels: dict[str, str]
    _start: float = field(default_factory=monotonic)
    _first: float | None = None
    _usage: Totals[str] = field(default_factory=Totals)

    def select(self, *, provider: str, model: str) -> None:
        self.labels.update(_identity(provider, model))

    def first_output(self) -> None:
        if self._first is None:
            self._first = monotonic() - self._start

    def usage(self, event: Mapping) -> None:
        """Consume incremental usage once, including usage before a rejection or timeout."""
        for kind in ("input", "output", "cached"):
            count = event.get(kind)
            if isinstance(count, int) and count >= 0:
                self._usage[kind] += count

    def finish(self, run_id: str, number: int, outcome: str, reason: str) -> None:
        seconds = monotonic() - self._start
        _elapsed.labels(**self.labels).observe(seconds)
        if self._first is not None:
            _first.labels(**self.labels).observe(self._first)
        _attempts.labels(**self.labels, outcome=outcome, reason=reason).inc()
        for kind, value in self._usage.items():
            _tokens.labels(**self.labels, outcome=outcome, kind=kind).inc(value)
        cost = _estimate(self.labels["provider"], self._usage)
        if cost is not None:
            _cost.labels(**self.labels, outcome=outcome).inc(cost)
        monitoring.event(
            "model_attempt",
            **self.labels,
            run=run_id,
            attempt=number,
            outcome=outcome,
            reason=reason,
            milliseconds=round(seconds * 1000),
        )


@dataclass
class Request:
    labels: dict[str, str]
    id: str = field(default_factory=lambda: secrets.token_hex(6))
    attempts: int = 0

    @contextmanager
    def attempt(self) -> Iterator[Attempt]:
        self.attempts += 1
        attempt = Attempt(self.labels)
        outcome, reason = "success", "none"
        try:
            yield attempt
        except BaseException as error:
            outcome, reason = _outcome(error)
            raise
        finally:
            attempt.finish(self.id, self.attempts, outcome, reason)


@contextmanager
def request(
    *, task: StrEnum, provider: str, model: str | None, web_search: bool = False
) -> Iterator[Request]:
    """One logical request, including validation and all retries."""
    name = str(task) if isinstance(task, StrEnum) else "other"
    run = Request(
        dict(task=name, web_search="true" if web_search else "false", **_identity(provider, model))
    )
    started = monotonic()
    outcome = "success"
    with _active.labels(name).track_inprogress():
        try:
            yield run
        except BaseException as error:
            outcome = "cancelled" if _outcome(error)[0] == "cancelled" else "error"
            raise
        finally:
            seconds = monotonic() - started
            _requests.labels(**run.labels, outcome=outcome).inc()
            _duration.labels(**run.labels).observe(seconds)
            _count.labels(**run.labels, outcome=outcome).observe(run.attempts)
            monitoring.event(
                "model_request",
                **run.labels,
                run=run.id,
                attempts=run.attempts,
                outcome=outcome,
                milliseconds=round(seconds * 1000),
            )


def start_worker():
    """Only the long-lived attention service enables this private scrape endpoint."""
    if port := os.getenv("BOK_WORKER_METRICS_PORT"):
        return start_http_server(int(port), addr="127.0.0.1", registry=registry)
    return None
