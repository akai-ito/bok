"""Opt-in Codex voice. Only signalling and task events pass through Bok."""

import json
import time
from contextlib import aclosing, suppress
from uuid import UUID, uuid4

from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from . import agent, engine, routing, setup


class Offer(BaseModel):
    model_config = ConfigDict(extra="forbid")
    sdp: str = Field(pattern=r"^v=0\r?\n", max_length=65536)
    thread: UUID | None = None
    model: str | None = Field(None, min_length=1, max_length=128)


class Transcript:
    """One ordinary Bok exchange per user utterance. No audio or raw RPC events."""

    def __init__(self, db, thread, model):
        self.db, self.thread, self.model = db, str(thread or uuid4()), model
        self.turn = str(uuid4())
        self.question = self.answer = ""
        self.tools = {}
        self.partial = ""
        self.files = []

    def interrupted(self):
        # The user can hang up before the final transcript event arrives.
        if self.partial.strip() and self.question:
            self.answer = self.join(self.partial.strip())
            self.partial = ""
            self.snapshot(interrupted=True)

    def join(self, text):
        return "\n\n".join(filter(None, [self.answer, text]))

    def spoken(self, role, text):
        if role == "user":
            if self.question:
                self.interrupted()
                self.turn = str(uuid4())
                self.answer = ""
                self.tools = {}
                self.files = []
            self.question = text
            self.db.begin(self.turn, self.thread, text)
        elif role == "assistant":
            self.partial = ""
            self.answer = self.join(text)
        return self.snapshot()

    def activity(self, step):
        ref = step["ref"]
        previous = self.tools.get(ref, {})
        now = time.time()
        started = previous.get("startedAt", now)
        self.tools[ref] = {**previous, **step, "startedAt": started}
        if step["state"] == "finished":
            self.tools[ref]["elapsed"] = round(now - started, 2)
        return self.snapshot()

    def snapshot(self, interrupted=False):
        # A delegation can precede the final user transcript. Buffer its activity.
        if not self.question:
            return None
        result = {
            "model": self.model,
            "tools": list(self.tools.values()),
            "status": "complete" if self.answer and not interrupted else "interrupted",
        }
        if self.files:
            result["files"] = list(self.files)
        self.db.finish(self.turn, self.answer, result)
        return {
            "type": "exchange",
            "thread": self.thread,
            "turn": {
                "id": self.turn,
                "question": self.question,
                "answer": self.answer,
                "result": result,
            },
        }


async def conversation(offer, home, db):
    model = offer.model or routing.defaults(db)["chat"]
    log = Transcript(db, offer.thread, model)
    assistant = agent.Assistant(home, db, log.turn) if setup.load(home)["complete"] else None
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
            history = db.history(str(offer.thread), 3)
            params["initialItems"] += [
                {"role": role, "text": turn[key][-1000:]}
                for turn in history
                if turn["result"].get("status", "complete") == "complete"
                for role, key in (("user", "question"), ("assistant", "answer"))
                if turn[key].strip()
            ]
        await send({"id": 4, "method": "thread/realtime/start", "params": params})
        try:
            async with aclosing(engine.turn_events(events(), tid, assistant)) as incoming:
                async for event, result in incoming:
                    method = event.get("method")
                    p = event.get("params") or {}
                    if p.get("threadId", tid) != tid:
                        continue
                    if method == "thread/realtime/sdp":
                        yield {"type": "answer", "sdp": p["sdp"]}
                    elif method == "thread/realtime/transcript/delta":
                        if p["role"] == "assistant":
                            log.partial += p["delta"]
                        yield {"type": "partial", "role": p["role"], "text": p["delta"]}
                    elif method == "thread/realtime/transcript/done":
                        if p["role"] in ("user", "assistant") and p["text"].strip():
                            snapshot = log.spoken(p["role"], p["text"].strip())
                            if assistant:
                                assistant.turn = log.turn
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
                        text, image, ok = result or (None, None, True)
                        if result and assistant.files:
                            log.files.extend(assistant.files)
                            assistant.files.clear()
                        step = {
                            "type": "tool",
                            "ref": p.get("callId") or p.get("itemId") or str(event["id"]),
                            "state": "started" if result is None else "finished",
                            "label": p["tool"].replace("_", " ").capitalize(),
                            **engine.activity(p["tool"], p["arguments"], text, ok),
                        }
                        if snapshot := log.activity(step):
                            yield snapshot
                        if result is None:
                            continue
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
            log.interrupted()
            with suppress(OSError):
                await send({"id": 5, "method": "thread/realtime/stop", "params": {"threadId": tid}})


def install(app, home, db):
    @app.post("/v1/voice/live")
    async def live(offer: Offer):
        async def stream():
            try:
                async with aclosing(conversation(offer, home, db)) as incoming:
                    async for event in incoming:
                        yield json.dumps(event) + "\n"
            except (engine.ModelError, OSError, TimeoutError) as exc:
                message = str(exc) if isinstance(exc, engine.ModelError) else "Voice session ended."
                yield json.dumps({"type": "error", "text": message}) + "\n"

        return StreamingResponse(stream(), media_type="application/x-ndjson")
