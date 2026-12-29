"""Opt-in Codex voice. Only signalling and task events pass through Bok."""

import json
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


class VoiceLookups(agent.Assistant):
    # Assistant.call checks this same catalog before executing each request.
    def catalog(self, studio=False):
        return [
            t
            for t in super().catalog()
            if t["name"] in ("search_sources", "open_item", "mailbox_info")
        ]

    def instructions(self):
        return (
            " Use Bok lookups only on request. No changes, exports or external actions."
            " If a requirement is missing or blocked, stop immediately. Explain what is"
            " blocked, why, what changed and what is needed. Request the specific upload"
            " if needed. Wait for resolution or explicit changes. Never substitute."
        )

    def run(self, name, args):
        if name == "open_item" and args.get("part") is not None:
            raise ValueError("Voice cannot export attachments.")
        return super().run(name, args)


async def conversation(offer, home, db):
    async with engine.app_server() as (root, rpc, send, events):
        account = (await rpc(2, "account/read", {"refreshToken": False})).get("account") or {}
        if account.get("type") != "chatgpt" or account.get("planType") not in (
            "pro",
            "prolite",
            "promax",
        ):
            raise engine.ModelError("Sign in to Codex with ChatGPT Pro on the Bok server.")
        model = offer.model or routing.defaults(db)["chat"]
        assistant = None
        if setup.load(home)["complete"]:
            assistant = VoiceLookups(home, db, str(uuid4()))
            assistant.full = False
        options = engine.thread_options(root, model, assistant)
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
            "transport": {"type": "webrtc", "sdp": offer.sdp},
        }
        if offer.thread:
            history = db.history(str(offer.thread), 3)
            params["initialItems"] = [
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
                    elif method == "thread/realtime/transcript/done":
                        yield {"type": "transcript", "role": p["role"], "text": p["text"]}
                    elif method == "item/tool/call":
                        if not assistant:
                            raise engine.ModelError("Lookups are unavailable.")
                        if result is None:
                            yield {"type": "lookup"}
                            continue
                        text, _, ok = result
                        await send(
                            {
                                "id": event["id"],
                                "result": {
                                    "success": ok,
                                    "contentItems": [{"type": "inputText", "text": text}],
                                },
                            }
                        )
                    elif method == "thread/realtime/closed":
                        return
                    elif method in ("thread/realtime/error", "error") and not p.get("willRetry"):
                        raise engine.ModelError("Codex couldn’t continue live voice.")
        finally:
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
