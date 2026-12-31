"""Operational measurements. Labels are bounded and never include source content."""

import asyncio
import json
import secrets
import sys
import time
from contextvars import ContextVar
from datetime import datetime

from prometheus_client import CollectorRegistry, Gauge, Histogram, generate_latest
from prometheus_client.core import CounterMetricFamily

request_id = ContextVar("request_id", default=None)
ENGINES = {"studio", "codex", "decider", "web", "research"}
SOURCES = {
    "Calendar": "calendar",
    "Telegram": "telegram",
    "WhatsApp": "whatsapp",
    "Gmail Inbox": "gmail",
    "Gmail Sent": "gmail-sent",
    "Outlook Inbox": "outlook",
    "Outlook Sent": "outlook-sent",
    "iCloud Inbox": "icloud",
    "iCloud Sent": "icloud-sent",
}
TASKS = ("learning", "research", "media", "editorial", "practice")
registry = CollectorRegistry()
stages = Histogram(
    "bok_codex_stage_seconds",
    "Time in each Codex setup stage in this API process",
    ("stage",),
    buckets=(0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60, 120, 300, 600),
    registry=registry,
)


def begin():
    request_id.set(secrets.token_hex(6))


def event(name, **values):
    # Only generated IDs, constant categories, durations and exception class names.
    print(
        json.dumps({"event": name, "operation": request_id.get(), **values}, separators=(",", ":")),
        file=sys.stderr,
        flush=True,
    )


def stage(name, start):
    end = time.monotonic()
    stages.labels(name).observe(end - start)
    event("codex_stage", stage=name, milliseconds=round(1000 * (end - start)))
    return end


def model_call(engine, outcome, duration, first):
    event(
        "model_call",
        engine=engine if engine in ENGINES else "other",
        outcome=outcome if outcome in {"success", "error", "cancelled"} else "other",
        milliseconds=round(duration * 1000),
        first_ms=None if first is None else round(first * 1000),
    )


def heartbeat(db, tasks):
    rows = []
    for name, task in tasks.items():
        if task.done() and not task.cancelled() and task.exception() is not None:
            state = "failed"
        else:
            state = "ended" if task.done() else "running"
        rows.append((name, time.time(), state))
    with db.db() as c:
        c.executemany("INSERT OR REPLACE INTO worker_health VALUES (?,?,?)", rows)


async def supervise(db, tasks):
    while True:
        try:
            await asyncio.to_thread(heartbeat, db, tasks)
        except Exception as exc:  # noqa: BLE001 - telemetry must never suspend personal work
            event("heartbeat_error", error=type(exc).__name__)
        await asyncio.sleep(30)


def finished(name, task):
    if not task.cancelled():
        exc = task.exception()
        event("worker_exit", worker=name, error=type(exc).__name__ if exc else None)


class Usage:
    """Read additive SQLite totals shared by the API and the separate workers."""

    def __init__(self, db):
        self.db = db

    def collect(self):
        with self.db.db() as c:
            rows = c.execute("""SELECT engine,outcome,sum(calls),sum(seconds),sum(inputs),
                       sum(outputs),sum(cached) FROM usage GROUP BY engine,outcome""").fetchall()
            pairs = c.execute("""SELECT engine,sum(calls),sum(first),sum(seconds) FROM response_times
                               WHERE outcome='success' GROUP BY engine""").fetchall()
        calls = CounterMetricFamily(
            "bok_calls", "Recorded calls across processes", labels=["engine", "outcome"]
        )
        seconds = CounterMetricFamily(
            "bok_duration_seconds", "Total recorded call time", labels=["engine", "outcome"]
        )
        tokens = CounterMetricFamily(
            "bok_tokens", "Reported usage across processes", labels=["engine", "outcome", "kind"]
        )
        for engine, outcome, count, duration, inputs, outputs, cached in rows:
            if engine not in ENGINES or outcome not in {"success", "error", "cancelled"}:
                continue
            labels = [engine, outcome]
            calls.add_metric(labels, count)
            seconds.add_metric(labels, duration)
            for kind, value in (("input", inputs), ("output", outputs), ("cached", cached)):
                tokens.add_metric([*labels, kind], value)
        yield calls
        yield seconds
        yield tokens
        for index, metric in enumerate(("responses", "first_seconds", "finish_seconds"), start=1):
            series = CounterMetricFamily(
                "bok_paired_" + metric, "Successful calls with both timings", labels=["engine"]
            )
            for row in pairs:
                if row[0] in ENGINES:
                    series.add_metric([row[0]], row[index])
            yield series


def metrics(db, active, pending):
    health = CollectorRegistry()
    health.register(Usage(db))
    with db.db() as c:
        counts = dict(c.execute("SELECT status,count(*) FROM attention GROUP BY status"))
        stopped = c.execute("SELECT count(*) FROM sync WHERE status LIKE 'Stopped%'").fetchone()[0]
        sync = c.execute("SELECT source,last,status FROM sync").fetchall()
        tasks = c.execute("SELECT name,stamp,state FROM worker_health").fetchall()
    queue = Gauge("parallax_attention", "Background items", ["state"], registry=health)
    for state in ("pending", "working", "error", "interrupted"):
        queue.labels(state).set(counts.get(state, 0))
    Gauge("parallax_stopped_sources", "Stopped sync entries", registry=health).set(stopped)
    Gauge("parallax_active_chats", "Active chats and calls", registry=health).set(active)
    Gauge("parallax_background_tasks", "API background work", registry=health).set(pending)
    last = Gauge(
        "bok_sync_timestamp_seconds", "Last recorded sync timestamp", ["source"], registry=health
    )
    ready = Gauge("bok_sync_ready", "Source reports normal status", ["source"], registry=health)
    for source, stamp, status in sync:
        if source not in SOURCES:
            continue
        label = SOURCES[source]
        ready.labels(label).set(status in ("Synced", "Receiving", "Read only"))
        if stamp:
            last.labels(label).set(datetime.fromisoformat(stamp).timestamp())
    beat = Gauge(
        "bok_worker_timestamp_seconds", "Last task inspection", ["worker"], registry=health
    )
    running = Gauge("bok_worker_running", "Background task is running", ["worker"], registry=health)
    for name, stamp, state in tasks:
        if name in TASKS:
            beat.labels(name).set(stamp)
            running.labels(name).set(state == "running")
    return generate_latest(registry) + generate_latest(health)
