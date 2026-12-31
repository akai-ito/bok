"""Authenticated, single-owner HTTP API. No connectors run at startup."""

import asyncio
import json
import secrets
from datetime import date, timedelta
from http import HTTPStatus
from typing import Literal
from uuid import UUID, uuid4

import httpx
from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response, StreamingResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from pydantic import BaseModel, Field, ValidationError

from parallax.models import ModelError, ModelTimeout, ModelUnavailable, metrics, routing, studio
from parallax.models.codex import available_models

from . import (
    agent,
    conversations,
    discoveries,
    discovery_media,
    live_voice,
    mail_routes,
    mailbox,
    monitoring,
    personal,
    quotes,
    setup,
    uploads,
    voice,
)
from . import memory as notebook
from .chat import Chat, ChatService, LiveReply, public_result
from .steering import FollowUp
from .store import Store, stamp
from .uploads import MAX_COUNT


class ResearchRequest(BaseModel):
    focus: str = Field(default="", max_length=400)


class ChatEdit(BaseModel):
    title: str | None = Field(None, max_length=120)
    archived: bool | None = None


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


def chat_response(reply: LiveReply | list[dict], after=0):
    if isinstance(reply, LiveReply):
        if after > len(reply.lines):
            raise HTTPException(409)
        return StreamingResponse(
            reply.stream(after),
            media_type="application/x-ndjson",
            headers={"X-Accel-Buffering": "no"},
        )
    return Response(
        "".join(json.dumps(event) + "\n" for event in reply), media_type="application/x-ndjson"
    )


def make_app(home, key):
    if len(key) < 32 or not key.isascii():
        raise ValueError("Supply a private random access token.")
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    db = Store(home)
    db.recover()
    app.state.store = db

    conversations.install(app, db)
    quotes.install(app, home, db)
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
        return JSONResponse(status_code=409, content={"detail": str(exc)})

    @app.exception_handler(ModelError)
    async def model_error(request, exc):
        status = HTTPStatus.BAD_GATEWAY
        if isinstance(exc, ModelTimeout):
            status = HTTPStatus.GATEWAY_TIMEOUT
        elif isinstance(exc, ModelUnavailable):
            status = HTTPStatus.SERVICE_UNAVAILABLE
        return JSONResponse(status_code=status, content={"detail": str(exc)})

    def source_item(key):
        if setup.load(home)["complete"]:
            from . import tools

            return tools.library_item(home, db, key)
        return db.get(key)

    token_file = home / "metrics.token"
    scrape_key = token_file.read_text().strip() if token_file.is_file() else ""

    if scrape_key and (len(scrape_key) < 32 or not scrape_key.isascii() or scrape_key == key):
        raise ValueError("Use an independent random metrics token.")

    @app.middleware("http")
    async def owner(req: Request, call_next):
        auth = req.headers.get("authorization", "").encode()
        scrape = (
            req.method == "GET"
            and req.url.path == "/metrics"
            and scrape_key
            and secrets.compare_digest(auth, ("Bearer " + scrape_key).encode())
        )
        if not scrape and not secrets.compare_digest(auth, ("Bearer " + key).encode()):
            return Response(status_code=401)
        monitoring.begin()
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
        if req.url.path == "/v1/chat":
            limit = uploads.REQUEST_LIMIT
        if int(req.headers.get("content-length", "0")) > limit:
            return Response(status_code=413)
        if (
            req.url.path.startswith(
                (
                    "/v1/mail/",
                    "/v1/chat",
                    "/v1/discoveries",
                    "/v1/voice/",
                )
            )
            and (home / "setup.json").exists()
            and not setup.load(home)["complete"]
        ):
            return Response(status_code=409)
        r = await call_next(req)
        r.headers["Cache-Control"] = "no-store"
        r.headers["X-Request-ID"] = monitoring.request_id.get()
        if r.status_code >= 500:
            monitoring.event("http_error", status=r.status_code)
        return r

    @app.get("/v1/status")
    def status():
        return {"version": 1, "studio": bool(studio.STUDIO), "sources": db.statuses()}

    async def catalogue():
        try:
            return await available_models()
        except (OSError, ModelError, KeyError, ValueError, TypeError) as exc:
            raise HTTPException(502, "Couldn’t load the Codex model list.") from exc

    @app.get("/v1/models")
    async def models():
        return {"models": await catalogue(), "defaults": routing.defaults(db)}

    @app.get("/v1/studio")
    async def studio_info():
        try:
            return await studio.studio_model()
        except (httpx.HTTPError, ModelError, ValueError, TypeError) as exc:
            raise HTTPException(502, "Couldn’t read the Studio model.") from exc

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

    @app.get("/metrics")
    def scrape():
        current = monitoring.metrics(
            db, len(active), len(chats.background) + int(research_lock.locked())
        )
        return Response(
            generate_latest(metrics.registry) + current,
            headers={"Content-Type": CONTENT_TYPE_LATEST},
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
            "studio": bool(studio.STUDIO),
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
                found = await discoveries.research(db, brief.topic)
            except TimeoutError as exc:
                raise HTTPException(HTTPStatus.GATEWAY_TIMEOUT, "Research timed out.") from exc
            except OSError as exc:
                raise HTTPException(HTTPStatus.BAD_GATEWAY, "Research could not finish.") from exc
            return {"found": found is not None}

    @app.post("/v1/discoveries/{key}/research")
    async def research_again(
        key: str, scope: Literal["artwork", "article"], request: ResearchRequest | None = None
    ):
        row = db.get(key)
        if not discovery_media.eligible(row):
            raise HTTPException(404)
        if research_lock.locked():
            raise HTTPException(409, "Research in progress.")
        async with research_lock:
            try:
                if scope == "artwork":
                    found = await discovery_media.recover(db, row)
                else:
                    found = await discovery_media.refresh(
                        db, row, focus=request.focus if request else ""
                    )
            except TimeoutError as exc:
                raise HTTPException(HTTPStatus.GATEWAY_TIMEOUT, "Research timed out.") from exc
            except OSError as exc:
                raise HTTPException(HTTPStatus.BAD_GATEWAY, "Research could not finish.") from exc
            return {"found": found}

    @app.post("/v1/discoveries/{key}/{action}")
    def discovery_action(
        key: str,
        action: Literal[
            "saved", "dismissed", "read", "unread", "later", "hidden", "love", "unlove"
        ],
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

    @app.get("/v1/threads")
    def threads(
        archived: bool = False, offset: int = Query(0, ge=0), limit: int = Query(50, ge=1, le=100)
    ):
        return db.recent_chats(limit, offset, archived)

    @app.patch("/v1/threads/{thread}")
    async def edit_thread(thread: UUID, edit: ChatEdit):
        if str(thread) in active:
            raise HTTPException(409)
        title = edit.title.strip() if edit.title is not None else None
        if title == "" or (title is None and edit.archived is None):
            raise HTTPException(422)
        if not db.edit_chat(str(thread), title=title, archived=edit.archived):
            raise HTTPException(404)
        return {"ok": True}

    @app.delete("/v1/threads/{thread}")
    async def delete_thread(thread: UUID):
        if str(thread) in active:
            raise HTTPException(409)
        uploads.remove_thread(home, db, str(thread))
        if not db.edit_chat(str(thread), delete=True):
            raise HTTPException(404)
        return {"ok": True}

    @app.get("/v1/threads/{thread}")
    def history(thread: UUID):
        turns = db.history(str(thread))
        for turn in turns:
            public_result(turn)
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

    def make_draft(ref, item, answer):
        note = Note(title=("Re: " + item["title"])[:180], body=answer, origin=ref, source="Mail")
        return note_row("draft", note, item)

    chats = ChatService(home, db, active, source_item, make_draft)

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

    @app.get("/v1/workouts")
    def workouts(start: date, end: date):
        if not 0 < (end - start).days <= 366:
            raise HTTPException(422)
        # Health only needs local logs. Never wait on a calendar account.
        with db.db() as conn:
            return [
                db.unpack(row)
                for row in conn.execute(
                    "SELECT * FROM records WHERE kind='workout' AND date>=? AND date<? "
                    "ORDER BY date, id",
                    (start.isoformat(), end.isoformat()),
                )
            ]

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

    @app.get("/v1/turns/{turn}/stream")
    async def resume(turn: UUID, after: int = Query(0, ge=0)):
        return chat_response(chats.resume(str(turn)), after)

    @app.post("/v1/turns/{turn}/steer")
    async def steer(turn: UUID, follow: FollowUp):
        return {"steers": await chats.steer(str(turn), follow.model_dump(mode="json"))}

    @app.delete("/v1/turns/{turn}/generation")
    async def stop_generation(turn: UUID):
        await chats.stop(str(turn))
        return Response(status_code=204)

    @app.post("/v1/chat")
    async def ask(request: Request):
        # Bound chunked requests too. Validation failures must never echo uploaded bytes.
        body = bytearray()
        async for part in request.stream():
            if len(body) + len(part) > uploads.REQUEST_LIMIT:
                raise HTTPException(413)
            body.extend(part)
        try:
            chat = Chat.model_validate_json(body)
        except ValidationError:
            raise HTTPException(422, f"Check the question and up to {MAX_COUNT} uploads.") from None
        if not chat.uploads and len(body) > 2_000_000:
            raise HTTPException(413)
        del body
        if not chat.question.strip():
            raise HTTPException(422)
        if chat.temporary and (chat.thread or chat.draft_for):
            raise HTTPException(422)
        if (chat.mode != "codex" and chat.model) or (chat.mode == "auto" and chat.effort):
            raise HTTPException(422, "Choose Codex to specify a model.")
        return chat_response(await chats.start(chat))

    return app
