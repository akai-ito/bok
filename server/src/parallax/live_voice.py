"""Opt-in live calls with one history for speech and text. Audio stays on WebRTC."""

import asyncio
import json
import time
from contextlib import AsyncExitStack, aclosing, suppress
from copy import copy
from dataclasses import dataclass, field
from uuid import UUID, uuid4

from fastapi import HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from parallax.models import ModelError, Provider, Task, codex, metrics, routing

from . import agent, canvas, setup


class Offer(BaseModel):
    model_config = ConfigDict(extra="forbid")
    call: UUID = Field(default_factory=uuid4)
    native_answers: bool = False
    edits: canvas.Edits | None = None
    sdp: str = Field(pattern=r"^v=0\r?\n", max_length=65536)
    thread: UUID | None = None
    model: str | None = Field(None, min_length=1, max_length=128)


class CallValues(BaseModel):
    call: UUID
    thread: UUID
    revision: int = Field(ge=1)
    edits: canvas.Edits


class CallText(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    call: UUID
    thread: UUID
    turn: UUID
    text: str = Field(min_length=1, max_length=12000)


@dataclass
class Utterance:
    turn: str = field(default_factory=lambda: str(uuid4()))
    question: str = ""
    answer: str = ""
    source: str = "speech"
    complete: bool = False
    canvas: dict | None = None
    tools: dict = field(default_factory=dict)
    files: list = field(default_factory=list)


class Transcript:
    """One ordinary Bok exchange per final user utterance. No audio or raw RPC events."""

    def __init__(self, db, thread, model):
        self.db, self.thread, self.model = db, str(thread or uuid4()), model
        self.current = Utterance()
        self.owners = {}
        self.partial = ""

    @property
    def turn(self):
        return self.current.turn

    def interrupted(self):
        # The user can hang up before the final transcript event arrives.
        if self.partial.strip() and self.current.question:
            self.current.answer = self.join(self.partial.strip())
            self.partial = ""
            self.current.complete = False
            self.snapshot(self.current)

    def join(self, text):
        return "\n\n".join(filter(None, [self.current.answer, text]))

    def spoken(self, role, text, *, typed_turn=None):
        if role == "user":
            if self.current.question:
                self.interrupted()
                self.current = Utterance()
            if typed_turn:
                self.current.turn = str(typed_turn)
                self.current.source = "liveText"
            self.current.question = text
            self.db.begin(self.turn, self.thread, text)
        elif role == "assistant":
            self.partial = ""
            self.current.answer = self.join(text)
            self.current.complete = True
        return self.snapshot(self.current)

    def activity(self, step, files=()):
        ref = step["ref"]
        owner = self.owners.setdefault(ref, self.current)
        previous = owner.tools.get(ref, {})
        now = time.time()
        started = previous.get("startedAt", now)
        owner.tools[ref] = {**previous, **step, "startedAt": started}
        if step["state"] == "finished":
            self.owners.pop(ref)
            owner.tools[ref]["elapsed"] = round(now - started, 2)
            owner.files.extend(files)
        return self.snapshot(owner)

    def snapshot(self, item):
        # A delegation can precede the final user transcript. Buffer its activity.
        if not item.question:
            return None
        result = {
            "model": self.model,
            "voiceInput": item.source,
            "tools": list(item.tools.values()),
            "status": "complete" if item.complete else "interrupted",
        }
        if item.canvas:
            result["canvas"] = item.canvas
        if item.files:
            result["files"] = list(item.files)
        self.db.finish(item.turn, item.answer, result)
        return {
            "type": "exchange",
            "thread": self.thread,
            "turn": {
                "id": item.turn,
                "question": item.question,
                "answer": item.answer,
                "result": result,
            },
        }


class LiveInput:
    """One reader owns the Codex stream, including acknowledgments for typed input."""

    def __init__(self, offer, db):
        self.log = Transcript(db, offer.thread, offer.model or routing.defaults(db)["chat"])
        self.send = None
        self.pending = None
        self.echo = None
        self.typed_turn = None
        self.handoffs = set()
        self.view = (
            canvas.context(db, self.log.thread, offer.edits) if offer.native_answers else None
        )
        self.revision = 0
        self.updates = asyncio.Queue()

    def edit(self, message):
        if message.revision <= self.revision:
            return
        view = self.view
        if not view or view["id"] != str(message.edits.id):
            view = canvas.context(self.log.db, self.log.thread, message.edits)
        if not view:
            raise HTTPException(409, "This view is no longer available.")
        self.view = {**view, "values": json.loads(message.edits.values)}
        self.revision = message.revision

    async def answer(self, owner, args):
        request = args.get("request")
        if not isinstance(request, str) or not 0 < len(request) <= 12000:
            return ("Missing or invalid request.", None, False)
        prior = self.view
        before = owner.canvas
        try:
            async with asyncio.timeout(160):
                async for view in canvas.voice_program(
                    self.log.model, request, owner, prior, args.get("update")
                ):
                    if owner.question and not self.log.db.existing(owner.turn):
                        return ("The turn is no longer available.", None, False)
                    owner.canvas = view
                    edits = (
                        self.view["values"] if self.view and self.view["id"] == view["id"] else {}
                    )
                    self.view = {
                        "id": view["id"],
                        "values": edits,
                        "source": view["source"] or (prior or {}).get("source", ""),
                    }
                    if snapshot := self.log.snapshot(owner):
                        self.updates.put_nowait(snapshot)
            return ("Interactive answer on screen.", None, True)
        except (ModelError, TimeoutError, OSError):
            self.view = prior
            owner.canvas = before
            return ("Drawing failed. Tell the user the view could not be completed.", None, False)

    async def merged(self, source):
        # A single consumer serializes transcript and visual snapshots. Emit
        # intermediate drawings even when the voice provider is waiting for a tool.
        reader = asyncio.create_task(anext(source, None))
        update = asyncio.create_task(self.updates.get())
        try:
            while True:
                done, _ = await asyncio.wait([reader, update], return_when=asyncio.FIRST_COMPLETED)
                if update in done:
                    yield update.result()
                    update = asyncio.create_task(self.updates.get())
                if reader in done:
                    item = reader.result()
                    if item is None:
                        break
                    yield item
                    reader = asyncio.create_task(anext(source, None))
        finally:
            reader.cancel()
            update.cancel()
            await asyncio.gather(reader, update, return_exceptions=True)

    def close(self):
        self.send = None
        if self.pending:
            self.pending[1].set_result(False)
            self.pending = None

    async def append(self, message):
        key = str(message.turn)
        if self.log.thread != str(message.thread) or not self.send:
            raise HTTPException(409, "The call is no longer available.")
        old = self.log.db.existing(key)
        if old:
            if (
                old["thread"] == self.log.thread
                and old["question"] == message.text
                and old["result"].get("voiceInput") == "liveText"
            ):
                return
            raise HTTPException(409, "Turn identifier already used.")
        if self.pending:
            current, accepted = self.pending
            if current != message:
                raise HTTPException(409, "Wait for the preceding message.")
        else:
            accepted = asyncio.get_running_loop().create_future()
            self.pending = message, accepted
            try:
                await self.send(
                    {
                        "id": "live-text-" + key,
                        "method": "thread/realtime/appendText",
                        "params": {"threadId": self.tid, "role": "user", "text": message.text},
                    }
                )
            except OSError:
                self.close()
        try:
            if await asyncio.wait_for(asyncio.shield(accepted), timeout=15):
                return
        except TimeoutError:
            pass
        raise HTTPException(502, "Couldn’t confirm delivery. Check the conversation.")

    def acknowledge(self, event):
        if not self.pending:
            return None
        message, accepted = self.pending
        if event.get("id") != "live-text-" + str(message.turn):
            return None
        if "error" in event or "result" not in event:
            self.pending = None
            accepted.set_result(False)
            return None
        snapshot = self.log.spoken("user", message.text, typed_turn=message.turn)
        self.pending = None
        self.echo = message.text
        self.typed_turn = self.log.turn
        accepted.set_result(True)
        return dict(snapshot, role="user")

    async def handoff(self, item):
        # V3 delegates speech automatically. Before the first spoken input it
        # can instead request a handoff with two empty transcript fields. In
        # that case there is no backing turn, even though the user typed one.
        if not isinstance(item, dict) or item.get("type") != "handoff_request":
            return
        ref = item.get("handoff_id")
        if not isinstance(ref, str) or not ref or ref in self.handoffs:
            return
        self.handoffs.add(ref)
        typed, self.typed_turn = self.typed_turn, None
        current = self.log.current
        if (
            typed != current.turn
            or current.source != "liveText"
            or current.tools
            or item.get("input_transcript") != ""
            or item.get("active_transcript") != []
        ):
            return
        await self.send(
            {
                "id": "typed-handoff-" + typed,
                "method": "turn/start",
                "params": {
                    "threadId": self.tid,
                    "input": [{"type": "text", "text": current.question, "text_elements": []}],
                },
            }
        )

    def is_echo(self, text):
        # Some transports echo the inserted user text without speech deltas.
        if self.pending and text == self.pending[0].text:
            return True
        echo, self.echo = self.echo, None
        return text == echo


def recent_items(db, thread):
    for turn in db.conversation_history(thread):
        inputs = [turn["question"]] + [s["text"] for s in turn["result"].get("steers", [])]
        for role, text in (("user", "\n".join(inputs)), ("assistant", turn["answer"])):
            if text.strip():
                if len(text) > 4000:
                    text = text[:1500] + " … " + text[-2490:]
                yield {"role": role, "text": text}


def tool_step(event, result=None):
    p = event["params"]
    text, _, ok = result or (None, None, True)
    return {
        "type": "tool",
        "ref": p.get("callId") or p.get("itemId") or str(event["id"]),
        "state": "started" if result is None else "finished",
        "label": p["tool"].replace("_", " ").capitalize(),
        **codex.activity(p["tool"], p["arguments"], text, ok),
    }


async def conversation(offer, home, db, call, finishing):
    log = call.log
    model = log.model
    assistant = agent.Assistant(home, db, log.turn) if setup.load(home)["complete"] else None

    def bind_tool(event):
        # Pin the audit and files as soon as a tool arrives, even if it must queue.
        step = tool_step(event)
        owner = log.owners.setdefault(step["ref"], log.current)

        async def invoke():
            actor = copy(assistant)
            actor.turn, actor.files = owner.turn, []
            p = event["params"]
            if offer.native_answers and p["tool"] == "show_answer":
                result = await call.answer(owner, p["arguments"])
            elif offer.native_answers and p["tool"] == "read_answer":
                result = (json.dumps(call.view or {"view": None}), None, True)
            else:
                result = await asyncio.to_thread(actor.call, p["tool"], p["arguments"])
            if owner.question and not db.existing(owner.turn):
                return result, None
            return result, log.activity(tool_step(event, result), actor.files)

        async def run():
            # Cancelling the audio stream cannot cancel an already-running provider.
            # Record its result on the original turn, without queuing any new calls.
            if event["params"]["tool"] in ("show_answer", "read_answer"):
                return await invoke()
            task = asyncio.create_task(invoke())
            finishing.add(task)
            task.add_done_callback(finishing.discard)
            return await asyncio.shield(task)

        return run

    shell = bool(assistant and assistant.full)
    server = codex.app_server(workspace=assistant.workspace) if shell else codex.app_server()
    async with AsyncExitStack() as stack:
        request = stack.enter_context(
            metrics.request(
                task=Task.LIVE_VOICE, provider=Provider.CODEX, model=None, web_search=True
            )
        )
        attempt = stack.enter_context(request.attempt())
        root, rpc, send, events = await stack.enter_async_context(server)
        account = (await rpc(2, "account/read", {"refreshToken": False})).get("account") or {}
        if account.get("type") != "chatgpt" or account.get("planType") not in (
            "pro",
            "prolite",
            "promax",
        ):
            raise ModelError("Sign in to Codex with ChatGPT Pro on the Bok server.")
        options = codex.thread_options(
            root, model, assistant, shell=shell, system_prompt=codex.INSTRUCTIONS
        )
        options["developerInstructions"] += (
            " If a requirement is missing or blocked, stop immediately. Explain what is"
            " blocked, why, what changed and what is needed. Request the specific upload"
            " if needed. Wait for resolution or explicit changes. Never substitute."
        )
        options["config"]["web_search"] = "live"
        options["modelProvider"] = "openai"
        if offer.native_answers and assistant:
            options["dynamicTools"].extend(canvas.TOOLS)
            options["developerInstructions"] += canvas.VOICE
        thread = await rpc(3, "thread/start", options)
        if thread["modelProvider"] != "openai" or thread["model"] != model:
            raise ModelError("The selected Codex model is unavailable.")
        attempt.select(provider=Provider.CODEX, model=thread["model"])
        tid = thread["thread"]["id"]
        params = {
            "threadId": tid,
            "version": "v3",
            "outputModality": "audio",
            "includeStartupContext": False,
            "initialItems": [
                {
                    "role": "developer",
                    "text": (
                        "This is one continuous chat. Treat spoken and typed input equally. "
                        "Keep prior corrections, including requests you did not finish answering. "
                        "Never repeat an action merely because an answer was interrupted. "
                        "If the result is uncertain, verify it at the source before retrying. "
                        "Let the user think aloud. When asked to wait, stay quiet until addressed. "
                        "Yield to interruptions, pick up the correction, and skip filler and recaps. "
                        "Delegate requests for tools and actions to Codex in this chat. "
                        + (
                            "Codex can run Bash commands on the Bok server. "
                            if shell
                            else "Server shell access is off. "
                        )
                        + "Report results only after Codex confirms them. If blocked, stop, "
                        "explain why, what changed and what is needed, and wait. Request the "
                        "specific upload if needed. Never substitute."
                    ),
                }
            ],
            "transport": {"type": "webrtc", "sdp": offer.sdp},
        }
        if offer.native_answers and assistant:
            params["initialItems"][0]["text"] += canvas.VOICE
            if call.view:
                params["initialItems"][0]["text"] += (
                    " An interactive view is already on screen. Read it before discussing it."
                )
        if offer.thread:
            params["initialItems"].extend(recent_items(db, log.thread))
        await send({"id": 4, "method": "thread/realtime/start", "params": params})
        try:
            async with aclosing(
                codex.turn_events(events(), tid, assistant, bind_tool=bind_tool)
            ) as incoming:
                async for event, result in incoming:
                    method = event.get("method")
                    p = event.get("params") or {}
                    if p.get("threadId", tid) != tid:
                        continue
                    if accepted := call.acknowledge(event):
                        yield accepted
                    elif method == "thread/realtime/itemAdded":
                        await call.handoff(p.get("item"))
                    elif method == "turn/started":
                        call.typed_turn = None
                    elif method == "thread/realtime/sdp":
                        call.tid, call.send = tid, send
                        yield {"type": "answer", "sdp": p["sdp"]}
                    elif method == "thread/tokenUsage/updated":
                        attempt.usage(codex.public_event(method, p))
                    elif method == "thread/realtime/transcript/delta":
                        part = {"type": "partial", "role": p["role"], "text": p["delta"]}
                        call.echo = None
                        if p["role"] == "user":
                            call.typed_turn = None
                        if p["role"] == "assistant":
                            attempt.first_output()
                            log.partial += p["delta"]
                            if log.current.question:
                                part["turnId"] = log.turn
                        yield part
                    elif method == "thread/realtime/transcript/done":
                        if p["role"] in ("user", "assistant") and p["text"].strip():
                            if p["role"] == "user" and call.is_echo(p["text"].strip()):
                                continue
                            call.echo = None
                            snapshot = log.spoken(p["role"], p["text"].strip())
                            if snapshot:
                                yield dict(snapshot, role=p["role"])
                    elif method in ("item/started", "item/completed") and (
                        p.get("item", {}).get("type")
                        in ("webSearch", "commandExecution", "fileChange")
                    ):
                        if snapshot := log.activity(codex.public_event(method, p)):
                            yield snapshot
                    elif method == "item/tool/call":
                        if not assistant:
                            raise ModelError("Chat tools are unavailable.")
                        if result is None:
                            if snapshot := log.activity(tool_step(event)):
                                yield snapshot
                            continue
                        (text, image, ok), snapshot = result
                        if snapshot:
                            yield snapshot
                        content = [{"type": "inputText", "text": text}]
                        if image:
                            content.append(
                                {
                                    "type": "inputImage",
                                    "imageUrl": "data:image/jpeg;base64," + image,
                                }
                            )
                        await send(
                            {"id": event["id"], "result": {"success": ok, "contentItems": content}}
                        )
                    elif method == "thread/realtime/closed":
                        return
                    elif method in ("thread/realtime/error", "error") and not p.get("willRetry"):
                        raise ModelError("Codex couldn’t continue live voice.")
        finally:
            call.close()
            log.interrupted()
            with suppress(OSError):
                await send({"id": 5, "method": "thread/realtime/stop", "params": {"threadId": tid}})


def install(app, home, db, active):
    calls = {}
    finishing = set()

    @app.post("/v1/voice/live/values")
    async def edit(message: CallValues):
        call = calls.get(message.call)
        if not call or call.log.thread != str(message.thread):
            raise HTTPException(409, "The call is no longer available.")
        call.edit(message)
        return {"ok": True}

    @app.post("/v1/voice/live/text")
    async def text(message: CallText):
        call = calls.get(message.call)
        if not call:
            raise HTTPException(409, "This call has ended.")
        await call.append(message)
        return {"turn": message.turn}

    class CallResponse(StreamingResponse):
        def __init__(self, offer, call):
            self.offer = offer
            self.call = call
            super().__init__(self.stream(), media_type="application/x-ndjson")

        async def __call__(self, scope, receive, send):
            # A disconnect can interrupt a write before or between generator yields.
            # The response owns the reservation even if the stream never starts.
            try:
                async with aclosing(self.body_iterator):
                    await super().__call__(scope, receive, send)
            finally:
                self.call.close()
                calls.pop(self.offer.call, None)
                active.discard(self.call.log.thread)

        async def stream(self):
            try:
                async with (
                    aclosing(conversation(self.offer, home, db, self.call, finishing)) as source,
                    aclosing(self.call.merged(source)) as incoming,
                ):
                    async for event in incoming:
                        yield json.dumps(event) + "\n"
            except (ModelError, OSError, TimeoutError) as exc:
                message = str(exc) if isinstance(exc, ModelError) else "Voice session ended."
                yield json.dumps({"type": "error", "text": message}) + "\n"

    @app.post("/v1/voice/live")
    async def live(offer: Offer):
        call = LiveInput(offer, db)
        thread = call.log.thread
        if thread in active or offer.call in calls:
            raise HTTPException(409, "This conversation is already active.")
        calls[offer.call] = call
        active.add(thread)
        return CallResponse(offer, call)
