"""Opt-in live calls with one history for speech and text. Audio stays on WebRTC."""

import asyncio
import json
import time
from contextlib import aclosing, suppress
from copy import copy
from dataclasses import dataclass, field
from uuid import UUID, uuid4

from fastapi import HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from . import agent, engine, routing, setup


class Offer(BaseModel):
    model_config = ConfigDict(extra="forbid")
    call: UUID = Field(default_factory=uuid4)
    sdp: str = Field(pattern=r"^v=0\r?\n", max_length=65536)
    thread: UUID | None = None
    model: str | None = Field(None, min_length=1, max_length=128)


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
        accepted.set_result(True)
        return dict(snapshot, role="user")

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
        **engine.activity(p["tool"], p["arguments"], text, ok),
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
            result = await asyncio.to_thread(actor.call, p["tool"], p["arguments"])
            if owner.question and not db.existing(owner.turn):
                return result, None
            return result, log.activity(tool_step(event, result), actor.files)

        async def run():
            # Cancelling the audio stream cannot cancel an already-running provider.
            # Record its result on the original turn, without queuing any new calls.
            task = asyncio.create_task(invoke())
            finishing.add(task)
            task.add_done_callback(finishing.discard)
            return await asyncio.shield(task)

        return run

    shell = bool(assistant and assistant.full)
    server = engine.app_server(workspace=assistant.workspace) if shell else engine.app_server()
    async with server as (root, rpc, send, events):
        account = (await rpc(2, "account/read", {"refreshToken": False})).get("account") or {}
        if account.get("type") != "chatgpt" or account.get("planType") not in (
            "pro",
            "prolite",
            "promax",
        ):
            raise engine.ModelError("Sign in to Codex with ChatGPT Pro on the Bok server.")
        options = engine.thread_options(root, model, assistant, shell=shell)
        options["developerInstructions"] += (
            " If a requirement is missing or blocked, stop immediately. Explain what is"
            " blocked, why, what changed and what is needed. Request the specific upload"
            " if needed. Wait for resolution or explicit changes. Never substitute."
        )
        options["config"]["web_search"] = "live"
        options["modelProvider"] = "openai"
        thread = await rpc(3, "thread/start", options)
        if thread["modelProvider"] != "openai" or thread["model"] != model:
            raise engine.ModelError("The selected Codex model is unavailable.")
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
        if offer.thread:
            params["initialItems"].extend(recent_items(db, log.thread))
        await send({"id": 4, "method": "thread/realtime/start", "params": params})
        try:
            async with aclosing(
                engine.turn_events(events(), tid, assistant, bind_tool=bind_tool)
            ) as incoming:
                async for event, result in incoming:
                    method = event.get("method")
                    p = event.get("params") or {}
                    if p.get("threadId", tid) != tid:
                        continue
                    if accepted := call.acknowledge(event):
                        yield accepted
                    elif method == "thread/realtime/sdp":
                        call.tid, call.send = tid, send
                        yield {"type": "answer", "sdp": p["sdp"]}
                    elif method == "thread/realtime/transcript/delta":
                        part = {"type": "partial", "role": p["role"], "text": p["delta"]}
                        call.echo = None
                        if p["role"] == "assistant":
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
                        if snapshot := log.activity(engine.public_event(method, p)):
                            yield snapshot
                    elif method == "item/tool/call":
                        if not assistant:
                            raise engine.ModelError("Chat tools are unavailable.")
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
                        raise engine.ModelError("Codex couldn’t continue live voice.")
        finally:
            call.close()
            log.interrupted()
            with suppress(OSError):
                await send({"id": 5, "method": "thread/realtime/stop", "params": {"threadId": tid}})


def install(app, home, db, active):
    calls = {}
    finishing = set()

    @app.post("/v1/voice/live/text")
    async def text(message: CallText):
        call = calls.get(message.call)
        if not call:
            raise HTTPException(409, "This call has ended.")
        await call.append(message)
        return {"turn": message.turn}

    @app.post("/v1/voice/live")
    async def live(offer: Offer):
        call = LiveInput(offer, db)
        thread = call.log.thread
        if thread in active or offer.call in calls:
            raise HTTPException(409, "This conversation is already active.")
        calls[offer.call] = call
        active.add(thread)

        async def stream():
            try:
                async with aclosing(conversation(offer, home, db, call, finishing)) as incoming:
                    async for event in incoming:
                        yield json.dumps(event) + "\n"
            except (engine.ModelError, OSError, TimeoutError) as exc:
                message = str(exc) if isinstance(exc, engine.ModelError) else "Voice session ended."
                yield json.dumps({"type": "error", "text": message}) + "\n"
            finally:
                call.close()
                calls.pop(offer.call, None)
                active.discard(thread)

        return StreamingResponse(stream(), media_type="application/x-ndjson")
