"""Create a new, isolated example store for UI tests. Never connects to accounts."""

import argparse
import os
import secrets
from datetime import UTC, datetime
from pathlib import Path

from parallax.mail import envelope
from parallax.store import Store


def plans(today):
    def time(hour, minute=0):
        return (
            today.astimezone()
            .replace(hour=hour, minute=minute, second=0, microsecond=0)
            .isoformat()
        )

    return [
        {
            "id": "workshop",
            "kind": "event",
            "date": time(10),
            "title": "Printmaking",
            "body": "10:00 – 12:30\nNorth studio\nTentative",
            "source": "Calendar",
            "meta": {"uid": "demo-calendar", "status": "tentative", "end": time(12, 30)},
        },
        {
            "id": "screening",
            "kind": "event",
            "date": time(19, 30),
            "title": "Short film screening",
            "body": "19:30 – 21:00\nCinema 2\nConfirmed",
            "source": "Calendar",
            "meta": {"uid": "demo-screening", "status": "confirmed", "end": time(21)},
        },
    ]


def seed(home):
    home.mkdir(mode=0o700, parents=True, exist_ok=False)
    (home / "access.token").write_text(secrets.token_urlsafe(36))
    d = Store(home)
    today = datetime.now(UTC)
    letter = envelope(
        b"From: Workshop <studio@example.org>\nSubject: Saturday printmaking\nMessage-ID: <demo@example.org>\n\nWould you prefer the morning or the afternoon session?",
        "demo",
        today,
    )
    draft = {
        "id": "reply",
        "kind": "draft",
        "date": today.isoformat(),
        "title": "Re: Saturday printmaking",
        "source": "Draft",
        "meta": {**letter["meta"], "origin": letter["id"]},
        "body": "The morning session would be great. Should I bring my own paper?",
    }
    events = plans(today)
    d.put([letter, draft, *events])
    d.status("Mail", 1, "Example")
    d.status("Calendar", len(events), "Example")
    for name, calls, latency, first, inp, out in [
        ("decider", 184, 0.16, None, 120, 0),
        ("studio", 52, 1.21, 0.36, 710, 64),
        ("codex", 17, 8.52, 2.08, 1540, 213),
    ]:
        for _ in range(calls):
            d.meter(name, "success", latency, first, {"input": inp, "output": out})


if __name__ == "__main__":
    os.umask(0o077)
    p = argparse.ArgumentParser()
    p.add_argument("directory", type=Path)
    seed(p.parse_args().directory)
