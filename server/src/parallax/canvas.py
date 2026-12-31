"""Stream one native answer per turn. Never evaluate generated programs on the server."""

import html
import json
import re
import time
from contextlib import aclosing
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator

from parallax import models
from parallax.models import ModelError, Task, preferences
from parallax.prompts import TASK, json_input, render

from . import jsx


def text_request(question):
    return bool(
        re.search(
            r"\bno (?:widgets?|interactive (?:views?|controls?))\b|"
            r"(?:^|(?:\bin|\bas|\bonly|\buse|\bjust|\bgive me|\bwrite a|\bmake a|\bformat as|\bprefer|\bplease|\bwith)\s+)"
            r"(?:plain text|markdown)\b|\b(?:plain text|markdown) (?:only|please)\b",
            question,
            re.IGNORECASE,
        )
    )


class Edits(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    values: str = Field(max_length=15000)

    @field_validator("values")
    @classmethod
    def valid(cls, value):
        try:
            obj = json.loads(value)
            if isinstance(obj, dict) and len(obj) <= 240:
                return json.dumps(obj, ensure_ascii=False, allow_nan=False)
        except (RecursionError, ValueError):
            pass
        raise ValueError("Invalid values")


def context(db, thread, edits=None):
    """A client may select a view but never supply code for another thread."""
    for row in reversed(db.chats.history(thread)):
        view = row["result"].get("canvas")
        if view and (not edits or view["id"] == str(edits.id)):
            return {
                "id": view["id"],
                "source": view["source"],
                "values": json.loads(edits.values) if edits else {},
            }


# A marker has to start a line. Hold partial markers so even a one-character delta
# never leaks a code fence or a function body into the prose or voice transcript.
OPEN = re.compile(r"(?m)^[ \t]*```(bok-update|bok|jsx)[ \t]*\r?\n", re.IGNORECASE)
END = re.compile(r"(?m)^[ \t]*```[ \t]*\r?(?:\n|$)")
LIMIT = 32000


def captions(source):
    """Index literal captions for history without evaluating code or indexing state."""
    labels = []
    title = ""
    for tag, text in re.findall(r"<(Title|Heading|Text|Caption|Value)>([^<>{}]+)</\1>", source):
        text = html.unescape(text.strip())
        if tag in {"Title", "Heading"} and not title:
            title = text[:64]
        labels.append(text)
    for props in re.findall(r"<[A-Z]\w+\s+([^<>]+?)/?>", source):
        labels.extend(re.findall(r"""\blabel=["']([^"']+)["']""", props))
        for names in re.findall(r"\blabels=\{(\[[^\]]+\])\}", props):
            try:
                items = json.loads(names)
            except ValueError:
                continue
            labels.extend(item for item in items if isinstance(item, str))
    return {"heading": title, "captions": " ".join(dict.fromkeys(labels))[:4000]}


def checkbox_rows(source):
    """Recognize only literal checkboxes backed by named boolean state."""
    bindings = dict(
        re.findall(
            r"""\[\s*(\w+)\s*,\s*\w+\s*\]\s*=\s*useState\(\s*(?:false|true)\s*,\s*["']([\w.-]+)["']\s*\)""",
            source,
        )
    )
    rows = set()
    for tag in re.findall(r"<Check\s+[^<>]*?/>", source):
        label = re.search(r"""\blabel\s*=\s*["']([^"']+)["']""", tag)
        state = re.search(r"\bchecked\s*=\s*\{\s*(\w+)\s*\}", tag)
        if label and state and state[1] in bindings:
            rows.add((bindings[state[1]], label[1].strip().casefold()))
    return rows


class Stream:
    def __init__(self, turn, prior):
        self.turn = str(turn)
        self.prior = prior
        self.pending = ""
        self.body = None
        self.done = False
        self.last_at = 0.0
        self.last_size = 0
        self.previous_script = ""
        self.id = self.turn
        self.match_rows = set()
        if prior and prior.get("values"):
            rows = checkbox_rows(prior["source"])
            if len(rows) >= 2 and any(isinstance(prior["values"].get(k), bool) for k, _ in rows):
                self.match_rows = rows

    async def publish(self, final):
        body = self.body or ""
        if len(body) > LIMIT:
            raise ModelError("The interactive answer is too large.")
        if not final:
            if time.monotonic() - self.last_at < 0.18 or len(body) == self.last_size:
                return
            if not re.search(r"(?:/>|</\w+>)", body[self.last_size :]):
                return
            self.last_at, self.last_size = time.monotonic(), len(body)
        # A model can describe an extension correctly and still use the ordinary
        # fence. Resolve identity before emitting *any* controls. Otherwise early
        # taps would land on a new ID and vanish when the full list arrives.
        if self.match_rows and self.id == self.turn:
            keys = {k for k, _ in self.match_rows}
            if all(f'"{k}"' in body or f"'{k}'" in body for k in keys):
                if self.match_rows < checkbox_rows(body):
                    self.id = self.prior["id"]
                elif not final:
                    return
            self.match_rows.clear()
        try:
            code, script = await jsx.compile_answer(body, preview=not final)
        except (OSError, ValueError, TimeoutError):
            if final:
                raise ModelError("Bok couldn’t finish drawing this answer. Try again.") from None
            return
        if not final and self.previous_script == script:
            return
        self.previous_script = script
        yield {
            "type": "canvas",
            "canvas": {
                "id": self.id,
                "script": script,
                "source": code if final else "",
                "complete": final,
                **(captions(code) if final else {}),
            },
        }

    async def feed(self, delta):
        if self.done:
            if delta:
                yield {"type": "delta", "text": delta}
            return
        if self.body is None:
            self.pending += delta
            found = OPEN.search(self.pending)
            if not found:
                _, _, tail = self.pending.rpartition("\n")
                possible = tail.lstrip().lower()
                if possible and any(
                    marker.startswith(possible.rstrip())
                    for marker in ("```bok", "```bok-update", "```jsx")
                ):
                    visible, self.pending = self.pending[: len(self.pending) - len(tail)], tail
                else:
                    visible, self.pending = self.pending, ""
                if visible:
                    yield {"type": "delta", "text": visible}
                return
            if found.start():
                yield {"type": "delta", "text": self.pending[: found.start()]}
            if self.prior and found[1].lower() == "bok-update":
                self.id = self.prior["id"]
            self.body, self.pending = self.pending[found.end() :], ""
        else:
            self.body += delta
        end = END.search(self.body)
        if end:
            tail = self.body[end.end() :]
            self.body = self.body[: end.start()]
            self.done = True
            async for event in self.publish(True):
                yield event
            if tail:
                yield {"type": "delta", "text": tail}
        else:
            async for event in self.publish(False):
                yield event

    async def finish(self):
        if self.body is not None and not self.done:
            async for event in self.publish(True):
                yield event
        elif self.pending:
            yield {"type": "delta", "text": self.pending}


async def events(source, turn, prior):
    stream = Stream(turn, prior)
    async for item in source:
        if item["type"] == "delta":
            async for piece in stream.feed(item["text"]):
                yield piece
        else:
            if item["type"] == "revision":
                stream = Stream(turn, prior)
            yield item
    async for piece in stream.finish():
        yield piece


class Temporary(Edits):
    source: str = Field(max_length=LIMIT)


TOOLS = [
    {
        "name": "read_answer",
        "description": "Read the user's current interactive answer and live selections. Always check before discussing selections.",
        "type": "function",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "show_answer",
        "description": "Draw or revise an interactive answer on the iPhone during this call. Supply the request and all factual data in words.",
        "type": "function",
        "inputSchema": {
            "type": "object",
            "properties": {
                "request": {
                    "type": "string",
                    "description": "Complete task with any data needed to draw it.",
                },
                "update": {
                    "type": "boolean",
                    "description": "Modify the existing view and keep its inputs.",
                },
            },
            "required": ["request", "update"],
            "additionalProperties": False,
        },
    },
]


async def voice_program(options: preferences.Effective, request, owner, prior, update):
    """The selected visual model draws without any account tools, shell or web access."""
    query = {"request": request}
    if update and prior:
        query["current_view"] = prior
    stream = Stream(owner.turn, prior)
    stream.body = ""
    if prior and update:
        stream.id = prior["id"]
    async with aclosing(
        models.stream(
            task=Task.INTERACTIVE_ANSWER,
            model=options.selected(),
            timeout_seconds=options.timeout_seconds,
            input=json_input(query),
            instructions=render("interactive/voice.md.j2", components=jsx.COMPONENTS),
            base_instructions=TASK,
        )
    ) as source:
        async for part in source:
            if part["type"] == "revision":
                stream.body = ""
                stream.last_size = 0
            elif part["type"] == "delta":
                stream.body += part["text"]
                async for event in stream.publish(False):
                    yield event["canvas"]
    async for event in stream.publish(True):
        yield event["canvas"]
