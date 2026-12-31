"""Server-owned chat turns, including retries and disconnected subscribers."""

import asyncio
import hashlib
import json
import time
from contextlib import ExitStack
from dataclasses import dataclass, replace
from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from parallax import models
from parallax.models import Model, ModelError, Provider, Task, preferences, routing, studio
from parallax.models.codex import citations
from parallax.prompts import ASSISTANT, TASK
from parallax.prompts import chat as prompts

from . import agent, canvas, jsx, mail_routes, monitoring, personal, setup, uploads
from .steering import Inactive, Steering
from .uploads import MAX_COUNT, Upload


class Previous(BaseModel):
    question: str = Field(max_length=12000)
    answer: str = Field(max_length=32000)


class Chat(BaseModel):
    question: str = Field(min_length=1, max_length=12000)
    thread: UUID | None = None
    turn: UUID = Field(default_factory=uuid4)
    mode: Literal["codex", "auto", "studio"] = "codex"
    model: str | None = Field(None, min_length=1, max_length=128)
    effort: str | None = Field(None, min_length=1, max_length=32)
    temporary: bool = False
    native_answers: bool = False
    edits: canvas.Edits | None = None
    temporary_view: canvas.Temporary | None = None
    previous: list[Previous] = Field(default_factory=list, max_length=6)
    attach: list[str] = Field(default_factory=list, max_length=6)
    uploads: list[Upload] = Field(default_factory=list, max_length=MAX_COUNT)
    draft_for: str | None = None

    def binding(self, decoded):
        """Keep the retry key compatible with turns saved before optional fields existed."""
        fields = self.model_dump(mode="json", exclude={"turn", "thread", "uploads"})
        # Every typed turn saved before dictation was retired included this in its retry key.
        fields["dictated"] = False
        if not self.native_answers:
            fields.pop("native_answers", None)
        if self.temporary_view is None:
            fields.pop("temporary_view", None)
        if self.edits is None:
            fields.pop("edits", None)
        if decoded:
            fields["uploads"] = [(name, hashlib.sha256(data).hexdigest()) for name, data in decoded]
        return hashlib.sha256(json.dumps(fields, sort_keys=True).encode()).hexdigest()


def public_result(turn):
    result = turn["result"]
    result.pop("binding", None)
    result.pop("usage", None)
    for tool in result.get("tools", []):
        tool.pop("usage", None)
    if "citations" in result:
        result["citations"] = citations(turn["answer"])
    return result


def replay_events(chat, old, binding):
    if (
        old["result"].get("binding") != binding
        or old["question"] != chat.question
        or (chat.thread and old["thread"] != str(chat.thread))
    ):
        raise HTTPException(409, "Turn identifier already used.")
    if old["result"].get("status") != "complete":
        raise HTTPException(409, old["result"].get("status", "interrupted"))
    replay = [
        {"type": "start", "thread": old["thread"], "turn": str(chat.turn)},
        {"type": "delta", "text": old["answer"]},
    ]
    if "canvas" in old["result"]:
        replay.append({"type": "canvas", "canvas": old["result"]["canvas"]})
    public_result(old)
    replay.append({"type": "done", **old["result"]})
    return replay


def conversation_context(db, thread, chat):
    if chat.temporary:
        return [p.model_dump() for p in chat.previous]
    turns = db.chats.conversation_history(thread)
    return [
        {
            "question": turn["question"],
            **(
                {"follow_ups": [x["text"] for x in turn["result"]["steers"]]}
                if turn["result"].get("steers")
                else {}
            ),
            "answer": turn["answer"],
            **{k: turn["result"][k] for k in ("files", "uploads") if turn["result"].get(k)},
        }
        for turn in turns
    ]


async def documents(chat, db, source_item, assistant):
    """Load each selection once. Keep the mail original separate from model context."""
    origin = None
    if chat.draft_for and any(ref != chat.draft_for for ref in chat.attach):
        raise HTTPException(422, "Reply target must match the selected email.")
    docs = []
    for ref in dict.fromkeys(chat.attach + ([chat.draft_for] if chat.draft_for else [])):
        item = await asyncio.to_thread(source_item, ref)
        if not item:
            raise HTTPException(404)
        if ref == chat.draft_for:
            origin = item
            if item["meta"].get("isDraft") or item["meta"].get("outgoing"):
                raise HTTPException(422, "Choose a received message to reply to.")
        if db.restricted(item) and not assistant:
            raise HTTPException(403, "Messaging data is restricted to browsing.")
        if assistant and item["kind"] == "discovery":
            assistant.attach_discovery(item)
        if (
            ref == chat.draft_for
            and not item["meta"].get("complete")
            and not (
                assistant
                and item["meta"].get("provider")
                and item["meta"].get("truncated") is False
                and item["meta"].get("recipient")
            )
        ):
            raise HTTPException(422, "Open the original. Incomplete emails cannot be drafted.")
        if ref == chat.draft_for and item["kind"] != "mail":
            raise HTTPException(422)
        if assistant and item["kind"] == "message":
            from . import tools

            docs.append(await asyncio.to_thread(tools.message_document, db, item))
            continue
        doc = {
            k: item[k][: 120000 if chat.draft_for else 12000]
            for k in ("id", "title", "body", "date", "source")
        }
        if assistant:
            doc.update(
                {
                    k: item["meta"][k]
                    for k in (
                        "files",
                        "media",
                        "speaker",
                        "outgoing",
                        "isDraft",
                        "discovery",
                        "link",
                    )
                    if k in item["meta"]
                }
            )
        docs.append(doc)
    return docs, origin


@dataclass(repr=False, kw_only=True)
class Turn:
    """The validated request and the context captured before claiming a thread."""

    chat: Chat
    thread: str
    binding: str
    decoded: list[tuple[str, bytes]]
    assistant: agent.Assistant | None
    origin: dict | None
    payload: dict
    selected: Model
    options: preferences.Effective
    native: bool

    @property
    def id(self):
        return str(self.chat.turn)

    async def stage_uploads(self, db, result, staged):
        decoded = self.decoded
        if not decoded:
            return self.assistant
        if self.chat.temporary:
            files = [
                {"name": name, "bytes": len(data), "path": f"{i}/{name}"}
                for i, (name, data) in enumerate(decoded)
            ]
        else:
            write = asyncio.create_task(asyncio.to_thread(uploads.save, db, decoded, staged))
            try:
                files = await asyncio.shield(write)
            except asyncio.CancelledError:
                # Complete all registrations before rolling back the staged files.
                await write
                raise
            result["uploads"] = files
        self.payload["uploads"] = files
        actor = self.assistant or uploads.Reader(decoded, files)
        decoded.clear()
        return actor

    def run(self, actor, steering):
        chat = self.chat
        previous = self.payload["prior"]
        files = self.payload.get("uploads", [])
        prompt = prompts.conversation(
            payload=self.payload,
            connected=self.assistant is not None,
            draft=bool(chat.draft_for),
            components=jsx.COMPONENTS if self.native else None,
            photo_links={} if chat.draft_for else uploads.photo_links(files, previous),
        )
        stream = models.stream(
            task=Task.DRAFT if chat.draft_for else Task.CHAT,
            model=self.selected,
            input=prompt.input,
            instructions=prompt.instructions,
            base_instructions=TASK if chat.draft_for else ASSISTANT,
            query=chat.question,
            web_search=self.options.web_search,
            tools=actor,
            recent=routing.recent_context(previous) if not chat.draft_for else [],
            steering=None if chat.draft_for else steering,
            timeout_seconds=self.options.timeout_seconds,
        )
        if self.native:
            return canvas.events(stream, self.id, self.payload.get("current_view"))
        return stream


class LiveReply:
    """One producer per turn. A reconnect continues after the last delivered line."""

    def __init__(self):
        self.lines = []
        self.changed = asyncio.Event()
        self.task = None
        self.steering = Steering(self.publish)

    def publish(self, event):
        self.lines.append(json.dumps(event, ensure_ascii=False, allow_nan=False) + "\n")
        self.changed.set()

    async def produce(self, events, cleanup):
        try:
            async for event in events:
                self.publish(event)
        finally:
            try:
                self.steering.close()
                await events.aclose()
            finally:
                cleanup()

    async def stream(self, after=0):
        index = after
        while True:
            while index < len(self.lines):
                yield self.lines[index]
                index += 1
            if self.task.done():
                if not self.task.cancelled():
                    self.task.result()
                return
            self.changed.clear()
            try:
                await asyncio.wait_for(self.changed.wait(), timeout=8)
            except TimeoutError:
                yield "\n"

    def partial_answer(self):
        if not self.lines or json.loads(self.lines[-1]).get("type") == "done":
            return ""
        chunks = []
        for line in self.lines:
            event = json.loads(line)
            if event["type"] == "revision":
                chunks.clear()
            elif event["type"] == "delta":
                chunks.append(event["text"])
        return "".join(chunks)


class ChatTitle(BaseModel):
    model_config = ConfigDict(extra="forbid")
    title: str


async def name_chat(db, thread, provisional, question, answer):
    try:
        prompt = prompts.title(question=question, answer=answer)
        options = preferences.resolve(db, Task.CHAT_TITLE)
        result = await models.generate(
            task=Task.CHAT_TITLE,
            response_type=ChatTitle,
            model=options.selected(),
            instructions=prompt.instructions,
            base_instructions=TASK,
            input=prompt.input,
            timeout_seconds=options.timeout_seconds,
            max_attempts=options.max_attempts,
        )
        title = result.title.strip(' \t\n"“”.')
        if (
            2 <= len(title) <= 64
            and len(title.split()) <= 8
            and not any(s in title for s in ("\n", "?", "<", ">", "://", "**"))
            and not question.casefold().startswith(title.casefold())
        ):
            with db.db() as conn:
                conn.execute(
                    "UPDATE chats SET title=? WHERE id=? AND title=?", (title, thread, provisional)
                )
    except Exception as exc:  # noqa: BLE001 - naming is independent of a delivered answer
        db.stopped("Chat titles", type(exc).__name__)


class Answer:
    """Build the reply shared by the live stream and saved history."""

    def __init__(self, turn):
        docs = turn.payload["sources"]
        self.result = {"attachmentTitle": docs[0]["title"]} if docs else {}
        if docs and docs[0].get("body") and "earlier" in docs[0]:
            self.result["attachmentTitle"] += " · " + " ".join(docs[0]["body"].split())[:96]
        self.start = time.monotonic()
        self.searched = False
        self.title = None
        self.tools = {}
        self.started = {}
        self.chunks = []

    def tool(self, event):
        label = event.get("label")
        if label == "Web search":
            self.searched = True
        if label == "Working" or (label == "Progress" and not event.get("detail")):
            return event
        ref = event["ref"]
        if event["state"] == "started":
            self.started.setdefault(ref, time.time())
        if ref in self.started:
            event = dict(event, startedAt=self.started[ref])
            if event["state"] == "finished":
                event["elapsed"] = round(max(0, time.time() - self.started[ref]), 2)
        self.tools[ref] = event
        return event

    def observe(self, event):
        kind = event["type"]
        if kind == "title":
            self.title = event["label"]
            return None
        if kind == "tool":
            return self.tool(event)
        if kind == "canvas":
            self.result["canvas"] = event["canvas"]
        elif kind == "revision":
            self.chunks.clear()
            self.result.pop("canvas", None)
            self.result.pop("notice", None)
        elif kind == "delta":
            self.chunks.append(event["text"])
        elif kind in ("notice", "model"):
            self.result[kind] = event["label"]
        return event

    def complete(self, turn, steering):
        answer = "".join(self.chunks)
        if turn.chat.draft_for:
            first, _, explanation = answer.strip().partition("\n")
            if first.strip() == "BLOCKED":
                raise ModelError(explanation.strip() or "Draft blocked. Nothing was saved.")
            if not answer.strip() or canvas.OPEN.search(answer):
                raise ModelError("No draft text received. Nothing was saved.")
        if not answer.strip() and not self.result.get("canvas"):
            raise ModelError("Empty response.")
        if turn.assistant and turn.assistant.files:
            self.result["files"] = turn.assistant.files
        if self.tools:
            self.result["tools"] = list(self.tools.values())
        if self.searched and (links := citations(answer)):
            self.result["citations"] = links
        self.result["elapsed"] = round(time.monotonic() - self.start, 3)
        if steering.items:
            self.result["steers"] = steering.items
        return answer


class ChatService:
    """One per API process. Voice and chat share the set of occupied threads."""

    def __init__(self, home, db, active, source_item, make_draft):
        self.home = home
        self.db = db
        self.active = active
        self.source_item = source_item
        self.make_draft = make_draft
        self.live: dict[str, LiveReply] = {}
        self.slots = asyncio.Semaphore(3)
        self.background = set()

    def schedule(self, coro):
        task = asyncio.create_task(coro)
        self.background.add(task)
        task.add_done_callback(self.background.discard)

    def resume(self, turn: str) -> LiveReply | list[dict]:
        if reply := self.live.get(turn):
            return reply
        saved = self.db.chats.existing(turn)
        if not saved:
            raise HTTPException(404)
        if saved["result"].get("status") != "complete":
            raise HTTPException(409)
        # A finished reply replaces partial text, including when the last packet was lost.
        return [{"type": "snapshot", "text": saved["answer"], **public_result(saved)}]

    async def steer(self, turn: str, item: dict):
        reply = self.live.get(turn)
        if not reply:
            saved = self.db.chats.existing(turn)
            items = saved["result"].get("steers", []) if saved else []
            if item in items:
                return items
            raise HTTPException(409, "This answer is no longer running.")
        try:
            await reply.steering.send(item)
        except (Inactive, ConnectionError) as exc:
            raise HTTPException(409, "The running model did not accept this follow-up.") from exc
        return reply.steering.items

    async def stop(self, turn: str):
        if reply := self.live.get(turn):
            reply.task.cancel()
            await asyncio.gather(reply.task, return_exceptions=True)

    async def start(self, chat: Chat) -> LiveReply | list[dict]:
        turn = str(chat.turn)
        decoded = await asyncio.to_thread(uploads.decode, chat.uploads) if chat.uploads else []
        chat.uploads.clear()
        binding = chat.binding(decoded)
        if turn in self.live:
            raise HTTPException(409, "This question is already running.")
        if old := self.db.chats.existing(turn):
            return replay_events(chat, old, binding)
        thread = str(chat.thread or uuid4())
        if thread in self.active:
            raise HTTPException(409, "This conversation is already answering.")
        prepared = await self.prepare(chat, thread, binding, decoded)
        return self.launch(prepared)

    async def prepare(self, chat, thread, binding, decoded) -> Turn:
        home, db = self.home, self.db
        previous = conversation_context(db, thread, chat)
        settings = setup.load(home)
        task = Task.DRAFT if chat.draft_for else Task.CHAT
        changes = {}
        if "mode" in chat.model_fields_set or chat.model:
            changes["provider"] = chat.mode
        if chat.model:
            changes["model"] = chat.model
        if chat.effort:
            changes["reasoning"] = chat.effort
        try:
            options = preferences.resolve(db, task, turn=preferences.Overrides(**changes))
        except ValueError as exc:
            raise HTTPException(422, "Choose a supported model and reasoning level.") from exc
        selected = options.selected()
        if selected.provider == Provider.AUTO:
            route = preferences.resolve(db, Task.ROUTING)
            selected = replace(selected, routing_timeout_seconds=route.timeout_seconds)
        assistant = (
            agent.Assistant(
                home, db, str(chat.turn), draft=bool(chat.draft_for), allow_shell=options.shell
            )
            if settings["complete"] and not chat.temporary
            else None
        )
        docs, origin = await documents(chat, db, self.source_item, assistant)
        native = chat.native_answers and not chat.draft_for
        prior_view = None
        if chat.temporary and chat.temporary_view and native:
            item_view = chat.temporary_view
            prior_view = {
                "id": str(item_view.id),
                "source": item_view.source,
                "values": json.loads(item_view.values),
            }
        if native and not chat.temporary:
            prior_view = canvas.context(db, thread, chat.edits)
        payload = {"prior": previous, "sources": docs}
        if not chat.temporary:
            payload.update(setup.names(settings))
            memory = personal.notes(db)
            if (chat.draft_for or assistant) and memory.voice:
                payload["owner_writing_preferences"] = memory.voice
            if memory.profile:
                payload["owner_profile"] = memory.profile
        if chat.draft_for and origin["meta"].get("provider"):
            payload["mail_thread"] = await asyncio.to_thread(
                mail_routes.draft_context, home, origin
            )
        if prior_view:
            payload["current_view"] = prior_view
        payload["request"] = chat.question
        return Turn(
            chat=chat,
            thread=thread,
            binding=binding,
            decoded=decoded,
            assistant=assistant,
            origin=origin,
            payload=payload,
            selected=selected,
            options=options,
            native=native,
        )

    def launch(self, turn: Turn):
        # Preparing sources yields control. Recheck both IDs and claim them without awaiting.
        if (
            turn.thread in self.active
            or turn.id in self.live
            or (not turn.chat.temporary and self.db.chats.existing(turn.id))
        ):
            raise HTTPException(409, "This turn is already in progress or complete.")
        reply = LiveReply()
        if not turn.chat.temporary:
            self.db.chats.begin(turn.id, turn.thread, turn.chat.question)
        self.live[turn.id] = reply
        self.active.add(turn.thread)

        def cleanup():
            self.active.discard(turn.thread)
            self.live.pop(turn.id, None)
            if not turn.chat.temporary:
                partial = "" if turn.chat.draft_for else reply.partial_answer()
                if partial or reply.steering.items:
                    self.db.chats.interrupt(turn.id, partial, reply.steering.items)
                else:
                    self.db.chats.interrupt(turn.id)

        def finished(task):
            reply.changed.set()
            if task.cancelled():
                # A Stop before the first time slice skips produce's finally.
                if self.live.get(turn.id) is reply:
                    cleanup()
            else:
                task.exception()

        events = self.events(turn, reply.steering)
        reply.task = asyncio.create_task(reply.produce(events, cleanup))
        reply.task.add_done_callback(finished)
        return reply

    async def events(self, turn, steering):
        answer = Answer(turn)
        staged = ExitStack()
        try:
            yield {"type": "start", "thread": turn.thread, "turn": turn.id}
            async with self.slots, asyncio.timeout(turn.options.timeout_seconds):
                actor = await turn.stage_uploads(self.db, answer.result, staged)
                async for event in turn.run(actor, steering):
                    visible = answer.observe(event)
                    if visible is not None:
                        yield visible
            text = answer.complete(turn, steering)
            if not turn.chat.temporary:
                self.save(turn, text, answer, staged)
            yield {"type": "done", **answer.result}
        except Exception as e:  # noqa: BLE001 - redact provider errors at the transport boundary
            monitoring.event("chat_error", error=type(e).__name__)
            yield {
                "type": "error",
                "label": str(e)
                if isinstance(e, ModelError)
                else "Request stopped · " + type(e).__name__,
            }
        finally:
            staged.close()

    def save(self, turn, text, answer, staged):
        result = answer.result
        draft = None
        result["status"] = "complete"
        if turn.chat.draft_for:
            draft = self.make_draft(turn.chat.draft_for, turn.origin, text)
            result["draft"] = draft["id"]
        provisional = self.db.chats.finish(
            turn.id, text, result | {"binding": turn.binding}, draft, answer.title
        )
        # Commit file ownership only once history and the optional draft are durable.
        staged.pop_all()
        if turn.assistant and not draft:
            self.schedule(
                asyncio.to_thread(
                    personal.notify, self.db, turn.thread, result=result | {"preview_turn": turn.id}
                )
            )
            if provisional and studio.STUDIO and text:
                self.schedule(
                    name_chat(self.db, turn.thread, provisional, turn.chat.question, text)
                )
