"""Create a new, isolated example store for UI tests. Never connects to accounts."""

import argparse
import os
import secrets
from datetime import UTC, datetime
from pathlib import Path

from parallax.mail import envelope
from parallax.store import Store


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
    d.put(
        [
            letter,
            draft,
            {
                "id": "workshop",
                "kind": "event",
                "date": today.date().isoformat(),
                "title": "Printmaking",
                "body": "10:00 – 12:30\nTentative",
                "source": "Calendar",
                "meta": {"uid": "demo-calendar"},
            },
        ]
    )
    for name in ["Mail", "Calendar"]:
        d.status(name, 1, "Example")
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
