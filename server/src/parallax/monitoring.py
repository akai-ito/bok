"""Operational measurements. Labels are bounded and never include source content."""

import asyncio
import json
import secrets
import sys
import time
from contextvars import ContextVar
from datetime import datetime

from prometheus_client import CollectorRegistry, Gauge, Histogram, generate_latest

request_id = ContextVar("request_id", default=None)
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
TASKS = {"learning", "research", "media", "editorial"}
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


def metrics(db, active, pending):
    health = CollectorRegistry()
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
