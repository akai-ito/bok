"""Authenticated, single-owner HTTP API. No connectors run at startup."""

import asyncio
import hashlib
import json
import secrets
import time
from datetime import date, timedelta
from typing import Literal
from uuid import UUID, uuid4

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import Response, StreamingResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from pydantic import BaseModel, Field

from . import (
    agent,
    canvas,
    conversations,
    dictation,
    discoveries,
    live_voice,
    mail_routes,
    mailbox,
    personal,
    practice,
    routing,
    setup,
    visual_lab,
    voice,
)
from . import memory as notebook
from .answers import LIST_RULES, RULES, ChecklistOutput, Output, checklist_request
from .engine import ModelError, available_models
from .store import Store, stamp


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
    dictated: bool = False
    native_answers: bool = False
    edits: canvas.Edits | None = None
    temporary_view: canvas.Temporary | None = None
    previous: list[Previous] = Field(default_factory=list, max_length=6)
    attach: list[str] = Field(default_factory=list, max_length=6)
    draft_for: str | None = None


class ModelChoice(BaseModel):
    model: str = Field(min_length=1, max_length=128)


class Note(BaseModel):
    title: str = Field(min_length=1, max_length=180)
    body: str = Field(max_length=48000)
    source: str = Field(default="Personal", max_length=48)
    origin: str | None = Field(default=None, max_length=250)


class SetEntry(BaseModel):
    exercise: str = Field(min_length=1, max_length=100)
    amount: float = Field(gt=0, le=1e6)
    unit: Literal["reps", "sec", "m"]
    weight: float | None = Field(None, ge=0, le=5000)


class Workout(BaseModel):
    id: UUID = Field(default_factory=uuid4)
    day: date
    name: str = Field(min_length=1, max_length=90)
    duration: float = Field(ge=0, le=604800)
    sets: list[SetEntry] = Field(min_length=1, max_length=1000)
    linked: str | None = None


def make_app(home, key, *, runner=routing.run):
    if len(key) < 32 or not key.isascii():
        raise ValueError("Supply a private random access token.")
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    db = Store(home)
    db.recover()
    app.state.store = db
    background = set()

    def schedule(coro):
        task = asyncio.create_task(coro)
        background.add(task)
        task.add_done_callback(background.discard)

    conversations.install(app, db)
    practice.install(app, db, runner)
    dictation.install(app, db, runner)
    active = set()
    live_voice.install(app, home, db, active)
    voice.install(app, home)
    mail_routes.install(app, home, db)
    personal.install(app, home, db)
    agent.install(app, home)
    notebook.install(app, home)
    setup.install(app, home, db)

    @app.exception_handler(mailbox.MailError)
    async def mail_error(request, exc):
        from fastapi.responses import JSONResponse

        return JSONResponse(status_code=409, content={"detail": str(exc)})

    def source_item(key):
        if setup.load(home)["complete"]:
            from . import tools

            return tools.library_item(home, db, key)
        return db.get(key)

    slots = asyncio.Semaphore(3)
    visual_lab.install(app, db, slots)

    @app.middleware("http")
    async def owner(req: Request, call_next):
        if not secrets.compare_digest(
            req.headers.get("authorization", "").encode(), ("Bearer " + key).encode()
        ):
            return Response(status_code=401)
        if (
            req.method == "POST"
            and req.headers.get("content-type", "").split(";")[0] != "application/json"
        ):
            return Response(status_code=415)
        limit = (
            14_100_000
            if req.url.path.startswith("/v1/mail/") and req.url.path.endswith("/reply")
            else 2_000_000
        )
        if int(req.headers.get("content-length", "0")) > limit:
            return Response(status_code=413)
        if (
            req.url.path.startswith(
                (
                    "/v1/visual-lab",
                    "/v1/mail/",
                    "/v1/chat",
                    "/v1/discoveries",
                    "/v1/practice",
                    "/v1/voice/",
                )
            )
            and (home / "setup.json").exists()
            and not setup.load(home)["complete"]
        ):
            return Response(status_code=409)
        r = await call_next(req)
        r.headers["Cache-Control"] = "no-store"
        return r

    @app.get("/v1/status")
    def status():
        return {"version": 1, "studio": bool(routing.STUDIO), "sources": db.statuses()}

    async def catalogue():
        try:
            return await available_models()
        except (OSError, ModelError, KeyError, ValueError, TypeError) as exc:
            raise HTTPException(502, "Couldn’t load the Codex model list.") from exc

    @app.get("/v1/models")
    async def models():
        return {"models": await catalogue(), "defaults": routing.defaults(db)}

    @app.put("/v1/models/{purpose}")
    async def set_default(purpose: str, choice: ModelChoice):
        if purpose not in routing.PURPOSES:
            raise HTTPException(404)
        choices = await catalogue()
        if choice.model not in {m["id"] for m in choices}:
            raise HTTPException(422, "Model unavailable.")
        db.model_preferences(purpose, choice.model)
        return {"models": choices, "defaults": routing.defaults(db)}

    @app.get("/v1/receipts")
    def preferences():
        return {"enabled": db.receipts()}

    @app.put("/v1/receipts")
    def change_receipts(enabled: bool):
        return {"enabled": db.receipts(enabled)}

    @app.get("/v1/usage")
    def usage(days: int = Query(7, ge=1, le=365)):
        return db.totals(days)

    @app.get("/metrics")
    def metrics():
        return Response(
            generate_latest(routing.registry), headers={"Content-Type": CONTENT_TYPE_LATEST}
        )

    @app.get("/v1/search")
    def search(
        q: str = Query("", max_length=300),
        kind: str = "",
        progressive: bool = False,
        limit: int = Query(50, ge=1, le=200),
        offset: int = Query(0, ge=0, le=100000),
    ):
        if progressive:
            from . import tools

            async def batches():
                if not setup.load(home)["complete"]:
                    items = await asyncio.to_thread(db.search, q, kind, limit, offset)
                    yield json.dumps({"items": items, "pending": [], "errors": []}) + "\n"
                    return
                async for batch in tools.search_pages(home, db, q, kind, limit, offset):
                    yield json.dumps(batch, ensure_ascii=False) + "\n"

            return StreamingResponse(batches(), media_type="application/x-ndjson")
        if setup.load(home)["complete"]:
            from . import tools

            return tools.library_search(home, db, q, kind, limit, offset)
        return db.search(q, kind, limit, offset)

    @app.get("/v1/messages/{key}/context")
    def message_context(key: str):
        from . import tools

        row = db.get(key)
        if not row or row["kind"] != "message":
            raise HTTPException(404)
        return tools.chat_thread(db, row, 0)

    research_lock = asyncio.Lock()

    @app.get("/v1/home")
    def home_screen():
        # One round trip. The sidebar only needs titles, never full chat transcripts.
        chats = db.recent_chats(25)
        with db.db() as conn:
            update = conn.execute("""SELECT substr(answer,1,300) AS body,date FROM turns
                WHERE thread=(SELECT value FROM preferences WHERE key='updates.thread')
                AND json_extract(result,'$.update')=1 AND answer!=''
                ORDER BY date DESC LIMIT 1""").fetchone()
        return {
            "recent": chats,
            "update": dict(update) if update else None,
            "drafts": db.search("", "draft", 200, 0),
            "shelf": discoveries.shelf(db),
            "studio": bool(routing.STUDIO),
        }

    @app.get("/v1/discoveries")
    def discoveries_page(
        origin: str | None = Query(None, max_length=250),
        origins: str | None = Query(None, max_length=15000),
    ):
        if origin is None and origins is None:
            return discoveries.shelf(db)
        keys = list(
            dict.fromkeys(([origin] if origin else []) + (origins.split(",") if origins else []))
        )
        if not 1 <= len(keys) <= 60 or any(not k.strip() or len(k) > 250 for k in keys):
            raise HTTPException(422, "Choose up to 60 message IDs.")
        return discoveries.shelf(db, keys)

    @app.post("/v1/discoveries")
    async def explore(brief: discoveries.Brief):
        if research_lock.locked():
            raise HTTPException(409, "Research in progress.")
        async with research_lock:
            try:
                found = await discoveries.research(db, brief.topic, runner)
            except (TimeoutError, ModelError, OSError) as exc:
                raise HTTPException(502, "Research could not finish.") from exc
            return {"found": found is not None}

    @app.post("/v1/discoveries/{key}/{action}")
    def discovery_action(
        key: str, action: Literal["saved", "dismissed", "read", "unread", "later", "hidden"]
    ):
        if not discoveries.respond(db, key, action):
            raise HTTPException(404)
        return {"state": action}

    @app.get("/v1/records/{key}")
    def record(key: str):
        if key.startswith("chat-"):
            with db.db() as conn:
                hit = conn.execute(
                    """SELECT t.thread, c.title, t.date FROM turns t
                    JOIN chats c ON c.id=t.thread WHERE t.id=? AND c.archived=0
                    AND json_extract(t.result,'$.status')='complete'""",
                    (key[5:],),
                ).fetchone()
            if not hit:
                raise HTTPException(404)
            return {
                "id": hit[0],
                "title": hit[1] or "Bok",
                "date": hit[2],
                "kind": "chat",
                "source": "Bok",
                "body": "",
                "meta": {"match": key[5:]},
            }
        row = source_item(key)
        if not row:
            raise HTTPException(404)
        return row

    def dates(start, end):
        if setup.load(home)["complete"]:
            from . import tools

            return tools.library_dates(home, db, start, end)
        return db.dates(start.isoformat(), end.isoformat())

    @app.get("/v1/related/{key}")
    def related(key: str):
        source = source_item(key)
        if not source or source["kind"] not in ("draft", "mail"):
            raise HTTPException(404)
        address = (source["meta"].get("address") or "").strip().casefold()
        if not address or db.restricted(source):
            return []
        today = date.today()
        events = dates(today, today + timedelta(days=93))
        return [
            r
            for r in events
            if r["kind"] == "event"
            and r["meta"].get("status") != "cancelled"
            and address in {p.casefold() for p in r["meta"].get("people", [])}
        ][:4]

    @app.get("/v1/calendar")
    def calendar(start: date, end: date):
        if not start < end <= start + timedelta(days=370):
            raise HTTPException(422)
        return dates(start, end)

    @app.get("/v1/threads/{thread}")
    def history(thread: UUID):
        turns = db.history(str(thread))
        for turn in turns:
            turn["result"].pop("binding", None)
        return turns

    def note_row(kind, note, origin=None):
        if note.origin and not origin:
            origin = source_item(note.origin)
        if note.origin and not origin:
            raise HTTPException(404)
        restricted = note.source in ("Telegram", "WhatsApp") or (
            origin is not None and db.restricted(origin)
        )
        contact = (
            {
                k: origin["meta"].get(k)
                for k in ("address", "name", "recipient", "messageID", "provider", "outgoing")
            }
            if origin and origin["kind"] == "mail"
            else {}
        )
        return {
            "id": str(uuid4()),
            "date": stamp(),
            "kind": kind,
            "title": note.title,
            "body": note.body,
            "source": "Draft" if kind == "draft" else "Saved",
            "meta": {
                "origin": note.origin,
                "from": note.source,
                "restricted": restricted,
                **contact,
            },
        }

    @app.post("/v1/notes/{kind}")
    def save(kind: Literal["saved", "draft"], note: Note):
        row = note_row(kind, note)
        db.put([row])
        return row

    @app.put("/v1/drafts/{key}")
    def edit(key: str, note: Note):
        item = db.get(key)
        if not item or item["kind"] != "draft":
            raise HTTPException(404)
        if ("origin" in note.model_fields_set and item["meta"].get("origin") != note.origin) or (
            "source" in note.model_fields_set and item["meta"].get("from") != note.source
        ):
            raise HTTPException(409, "A draft cannot change its source.")
        # Mail may acknowledge the draft, or another view delete it, while editing.
        with db.db() as conn:
            row = conn.execute(
                """UPDATE records SET title=?, body=?, date=?
                   WHERE id=? AND kind='draft' RETURNING *""",
                (note.title, note.body, stamp(), key),
            ).fetchone()
        if row is None:
            raise HTTPException(404)
        return db.unpack(row)

    @app.post("/v1/drafts/{key}/queued")
    def queued(key: str):
        # Local acknowledgement from Apple's composer. Does not send mail.
        with db.db() as conn:
            conn.execute(
                "UPDATE records SET kind='queued',source='Queued in Mail' WHERE id=? AND kind='draft'",
                (key,),
            )
        record = db.get(key)
        if not record or record["kind"] != "queued":
            raise HTTPException(404)
        return record

    @app.post("/v1/workouts")
    def log(w: Workout):
        row = {
            "id": str(w.id),
            "kind": "workout",
            "title": w.name,
            "date": w.day.isoformat(),
            "source": "Training",
            "body": "\n".join(
                f"{s.exercise} · {s.amount:g} {s.unit}"
                + (f" · {s.weight:g} kg" if s.weight else "")
                for s in w.sets
            ),
            "meta": w.model_dump(mode="json"),
        }
        # A lost response can leave a completed session on the phone.
        db.put([row], insert_only=True)
        if db.get(row["id"]) != row:
            raise HTTPException(409, "This entry already exists with different content.")
        return row

    @app.delete("/v1/notes/{key}")
    def remove(key: str):
        if not db.delete(key):
            raise HTTPException(404)
        return Response(status_code=204)

    @app.post("/v1/chat")
    async def ask(chat: Chat):
        if not chat.question.strip():
            raise HTTPException(422)
        if chat.temporary and (chat.thread or chat.draft_for):
            raise HTTPException(422)
        if chat.mode in ("studio", "auto") and (chat.model or chat.effort):
            raise HTTPException(422, "Choose Codex to specify a model.")
        turn = str(chat.turn)
        exclude = {"turn", "thread"}
        if not chat.native_answers:
            exclude.add("native_answers")
        if chat.temporary_view is None:
            exclude.add("temporary_view")
        if chat.edits is None:
            exclude.add("edits")
        binding = hashlib.sha256(chat.model_dump_json(exclude=exclude).encode()).hexdigest()
        old = None if chat.temporary else db.existing(turn)
        if old:
            if (
                old["result"].get("binding") != binding
                or old["question"] != chat.question
                or (chat.thread and old["thread"] != str(chat.thread))
            ):
                raise HTTPException(409, "Turn identifier already used.")
            if old["result"].get("status") != "complete":
                raise HTTPException(409, old["result"].get("status", "interrupted"))
            replay = [
                {"type": "start", "thread": old["thread"], "turn": turn},
                {"type": "delta", "text": old["answer"]},
            ]
            if "panel" in old["result"]:
                replay.append({"type": "panel", "panel": old["result"]["panel"]})
            old["result"].pop("binding", None)
            replay.append({"type": "done", **old["result"]})
            return Response(
                "".join(json.dumps(e) + "\n" for e in replay), media_type="application/x-ndjson"
            )
        thread = str(chat.thread or uuid4())
        if thread in active:
            raise HTTPException(409, "This conversation is already answering.")
        previous = (
            [p.model_dump() for p in chat.previous]
            if chat.temporary
            else [
                {
                    "question": t["question"],
                    "answer": t["answer"],
                    "interactive": t["result"].get("panel"),
                    **({"files": t["result"]["files"]} if t["result"].get("files") else {}),
                }
                for t in db.conversation_history(thread)
            ]
        )
        settings = setup.load(home)
        assistant = (
            agent.Assistant(home, db, turn, draft=bool(chat.draft_for))
            if settings["complete"] and not chat.temporary
            else None
        )
        if chat.draft_for and any(ref != chat.draft_for for ref in chat.attach):
            raise HTTPException(422, "Reply target must match the selected email.")
        docs = []
        for ref in dict.fromkeys(chat.attach + ([chat.draft_for] if chat.draft_for else [])):
            item = await asyncio.to_thread(source_item, ref)
            if not item:
                raise HTTPException(404)
            if ref == chat.draft_for and (
                item["meta"].get("isDraft") or item["meta"].get("outgoing")
            ):
                raise HTTPException(422, "Choose a received message to reply to.")
            if db.restricted(item) and not assistant:
                raise HTTPException(403, "Messaging data is restricted to browsing.")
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
        task = chat.question
        if chat.draft_for:
            task = "Write only the requested draft reply to the last email. Never send it. " + task
        if assistant and chat.draft_for and "mode" not in chat.model_fields_set and not chat.model:
            chat.mode = settings["mail_model"]
        selected = chat.model or routing.defaults(db)["mail" if chat.draft_for else "chat"]
        native = chat.native_answers and not chat.draft_for
        prior_view = None
        if chat.temporary and chat.temporary_view and native:
            item_view = chat.temporary_view
            prior_view = {
                "id": str(item_view.id),
                "source": item_view.source,
                "values": json.loads(item_view.values),
            }
        if chat.native_answers and not chat.temporary and not chat.draft_for:
            prior_view = canvas.context(db, thread, chat.edits)
        checklist = not native and not chat.draft_for and checklist_request(task)
        payload = {"prior": previous, "sources": docs}
        if not chat.temporary:
            memory = personal.notes(db)
            if (chat.draft_for or assistant) and memory.voice:
                payload["owner_writing_preferences"] = memory.voice
            if memory.profile:
                payload["owner_profile"] = memory.profile
        if chat.draft_for and item["meta"].get("provider"):
            payload["mail_thread"] = await asyncio.to_thread(mail_routes.draft_context, home, item)
        if prior_view:
            payload["current_view"] = prior_view
        payload["request"] = task
        prompt = (
            (canvas.RULES if native else LIST_RULES if checklist else RULES)
            + (dictation.SPEECH_CONTEXT if chat.dictated else "")
            + "\n"
            + json.dumps(payload, ensure_ascii=False)
        )

        async def events():
            result = {"attachmentTitle": docs[0]["title"]} if docs else {}
            if docs and docs[0].get("body") and "earlier" in docs[0]:
                result["attachmentTitle"] += " · " + " ".join(docs[0]["body"].split())[:96]
            start = time.monotonic()
            engine = chat.mode
            outcome = "cancelled"
            first = None
            consumed = {}
            decided = False
            out = ChecklistOutput() if checklist else Output()
            try:
                yield {"type": "start", "thread": thread, "turn": turn}
                async with slots, asyncio.timeout(1200):
                    stream = runner(
                        chat.mode,
                        task,
                        prompt,
                        model=selected,
                        effort=chat.effort,
                        search=not chat.draft_for,
                        **({"assistant": assistant} if assistant else {}),
                    )
                    if native:
                        stream = canvas.events(stream, turn, prior_view)
                    async for event in stream:
                        kind = event["type"]
                        if kind == "canvas":
                            if first is None:
                                first = time.monotonic() - start
                            result["canvas"] = event["canvas"]
                        if (
                            kind == "tool"
                            and event.get("ref") == "route"
                            and event["state"] == "finished"
                        ):
                            db.meter(
                                "decider",
                                "success",
                                time.monotonic() - start,
                                None,
                                event.get("usage", {}),
                            )
                            decided = True
                            engine = event["engine"]
                        if kind == "tool" and event.get("label") == "Web search":
                            engine = "web"
                        if kind == "delta":
                            visible = out.feed(event["text"])
                            update = out.update() if checklist else None
                            if first is None and (visible or update):
                                first = time.monotonic() - start
                            if visible:
                                yield {"type": "delta", "text": visible}
                            if update:
                                result["panel"] = update["panel"]
                                yield update
                            continue
                        if kind == "usage":
                            for metric in ("input", "output", "cached"):
                                consumed[metric] = consumed.get(metric, 0) + event.get(metric, 0)
                            if event.get("cost") is not None:
                                consumed["cost"] = consumed.get("cost", 0) + event["cost"]
                            event = {"type": "usage", **consumed}
                            result["usage"] = event
                        if kind == "model":
                            result["model"] = event["label"]
                        yield event
                    for event in out.close():
                        if first is None and event["type"] in ("delta", "panel"):
                            first = time.monotonic() - start
                        if event["type"] == "notice":
                            result["notice"] = event["label"]
                        if "panel" in event:
                            result["panel"] = event["panel"]
                        yield event
                if chat.draft_for and not out.text.strip():
                    raise ModelError("No draft text received. Nothing was saved.")
                if not out.text.strip() and not result.get("panel") and not result.get("canvas"):
                    raise ModelError("Empty response.")
                if assistant and assistant.files:
                    result["files"] = assistant.files
                result["elapsed"] = round(time.monotonic() - start, 3)
                if not chat.temporary:
                    draft = None
                    result["status"] = "complete"
                    if chat.draft_for:
                        draft = note_row(
                            "draft",
                            Note(
                                title=("Re: " + item["title"])[:180],
                                body=out.text,
                                origin=chat.draft_for,
                                source="Mail",
                            ),
                            item,
                        )
                        result["draft"] = draft["id"]
                    db.finish(turn, out.text, result | {"binding": binding}, draft)
                    if assistant and not draft and runner is routing.run:
                        schedule(asyncio.to_thread(personal.notify, db, thread, result=result))
                outcome = "success"
                yield {"type": "done", **result}
            except Exception as e:  # noqa: BLE001 - redact provider errors at the transport boundary
                outcome = "error"
                yield {
                    "type": "error",
                    "label": str(e)
                    if isinstance(e, ModelError)
                    else "Request stopped · " + type(e).__name__,
                }
            finally:
                if engine == "auto" and not decided:
                    engine = "decider"
                db.meter(
                    engine,
                    outcome,
                    time.monotonic() - start,
                    first,
                    consumed,
                )

        async def lines():
            stream = events()
            try:
                async for event in stream:
                    yield json.dumps(event, ensure_ascii=False, allow_nan=False) + "\n"
            finally:
                try:
                    await stream.aclose()
                finally:
                    active.discard(thread)
                    if not chat.temporary:
                        db.interrupt(turn)

        if thread in active or (not chat.temporary and db.existing(turn)):
            raise HTTPException(409, "This turn is already in progress or complete.")
        if not chat.temporary:
            db.begin(turn, thread, chat.question)
        active.add(thread)
        return StreamingResponse(
            lines(), media_type="application/x-ndjson", headers={"X-Accel-Buffering": "no"}
        )

    return app
