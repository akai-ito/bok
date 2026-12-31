"""Manual OpenAI review of Studio decisions. Reports stay outside chats and search."""

import json
import os
import tempfile
from datetime import UTC, datetime, timedelta
from pathlib import Path

from parallax import models
from parallax.models import Model, Task, routing
from parallax.prompts import BACKGROUND
from parallax.prompts import background as prompts


def batches(db, days):
    cutoff = (datetime.now(UTC) - timedelta(days=days)).isoformat()
    with db.db() as conn:
        rows = conn.execute(
            """SELECT status,summary FROM attention WHERE finished>=?
            AND summary IS NOT NULL AND status IN ('complete','error','interrupted') ORDER BY finished""",
            (cutoff,),
        )
        batch = []
        size = 0
        for row in rows:
            example = json.loads(row["summary"])
            if "exchange" not in example or (
                example.get("model") != "studio" and "shadow" not in example
            ):
                continue
            if batch and size + len(row["summary"]) > 48000:
                yield batch
                batch = []
                size = 0
            batch.append(dict(example, status=row["status"]))
            size += len(row["summary"])
        if batch:
            yield batch


async def review(home, db, days):
    if not 1 <= days <= 30:
        raise ValueError("Choose 1 to 30 days.")
    sections = []
    total = 0
    for batch in batches(db, days):
        prompt = prompts.audit(batch, first_number=total + 1)
        report = await models.generate(
            task=Task.AUDIT,
            model=Model.codex(routing.defaults(db)["chat"]),
            base_instructions=BACKGROUND,
            instructions=prompt.instructions,
            input=prompt.input,
            timeout_seconds=20 * 60,
        )
        sections.append(report)
        total += len(batch)
    if not sections:
        return None
    directory = home / "audits"
    directory.mkdir(mode=0o700, exist_ok=True)
    report = f"# Studio review\n\n{total} decisions over {days} days.\n\n" + "\n\n---\n\n".join(
        sections
    )
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as tmp:
        tmp.write(report)
    path = directory / (datetime.now(UTC).strftime("%Y%m%dT%H%M%S%fZ") + ".md")
    os.replace(tmp.name, path)
    return Path(path)
