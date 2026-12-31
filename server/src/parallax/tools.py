"""Shared source tools. A search caches locators, never a searchable mail replica."""

import asyncio
import json
import threading
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime, timedelta
from typing import Annotated, Literal, get_args
from zoneinfo import ZoneInfo

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from . import archive, mail, mailbox, memory, organize, tools_contacts, tools_mail
from .mailbox import MailError
from .tools_mail import mail_history

__all__ = [
    "catalog",
    "execute",
    "library_dates",
    "library_item",
    "library_search",
    "mail_history",
    "search",
]

Provider = Literal["icloud", "outlook", "gmail"]
Source = Literal[
    "all",
    "mail",
    "calendar",
    "contacts",
    "whatsapp",
    "telegram",
    "memory",
    "chat",
    "saved",
    "discovery",
]


class Args(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Search(Args):
    query: str = Field(default="", max_length=500)
    source: Source | Annotated[list[Source], Field(min_length=1, max_length=9)] = "all"
    provider: Provider | None = None
    folder: str | None = None
    start: str | None = None
    end: str | None = None
    limit: int = Field(default=10, ge=1, le=50)
    offset: int = Field(default=0, ge=0, le=10000)


class Open(Args):
    id: str
    thread: bool = False
    part: int | None = None
    offset: int = Field(default=0, ge=0)


class Info(Args):
    provider: Provider | None = None


class Change(Args):
    id: str
    read: bool | None = None
    flagged: bool | None = None
    destination: str | None = None
    sender_action: Literal["block", "unblock", "unsubscribe"] | None = None


class Draft(Args):
    provider: Provider
    body: str
    reply_to: str | None = None
    reply_all: bool = False
    to: list[str] | None = None
    cc: list[str] | None = None
    subject: str | None = None
    sender: str | None = None
    files: list[str] = Field(default_factory=list, max_length=20)
    parts: list[int] = Field(default_factory=list, max_length=30)


class Calendar(Args):
    action: Literal["create", "update", "cancel", "restore", "delete"]
    id: str | None = None
    role: Literal["primary", "assistant"] | None = None
    scope: Literal["series", "occurrence"] | None = None
    title: str | None = None
    start: str | None = None
    end: str | None = None
    location: str | None = None
    notes: str | None = None
    free: bool | None = None


class Fact(Args):
    field: str
    value: str
    previous: str | None = None
    label: str | None = None


class Contact(Args):
    action: Literal["create", "update", "delete"]
    id: str | None = None
    changes: list[Fact] = Field(default_factory=list)


SPECS = {
    "search_sources": (
        Search,
        'Search all sources in parallel including live mail (sent and received), calendar, contacts, synced WhatsApp and Telegram, notebook memory, past Bok chats, saves and discoveries. Narrow with source, a single name or list (e.g. ["memory","calendar"] in one call). Do not mix all with named sources. Use simple literal text or empty query. Optional YYYY-MM-DD start inclusive, end exclusive. Memory dates are edits. Default calendar window -90 to +366 days. Use returned ids and check errors and sync freshness. For another page use exactly next_offset. Stop at null. Messaging matches body, chat, sender and media type. Quoted replies are context only. Try image for photos. History can be partial.',
    ),
    "open_item": (
        Open,
        "Open a result or trigger id. thread=true follows actual email headers or earlier chat messages. For messages, speaker wrote body. The nested in_reply_to has its own speaker. part exports an original mail attachment to the workspace, or 0 for a contact photo. offset pages body characters or thread items. Opening one message with media also checks other chats for matching files or similar photos.",
    ),
    "mailbox_info": (Info, "List live folders, addresses, aliases and change access."),
    "change_mail": (
        Change,
        "Set read and flagged independently. Optional one destination: archive, trash or an exact existing folder. Block also trashes. One-click unsubscribe needs a signed allowed host. Save replies before moving.",
    ),
    "save_draft": (
        Draft,
        "Save and verify in IMAP Drafts, never send. Use reply_to=email id with optional reply_all and original part numbers, OR to/cc arrays and subject for a new email. Use simple Markdown or HTML for formatting. Attach images using files with workspace paths. Configured signatures are automatic.",
    ),
    "calendar_event": (
        Calendar,
        "Edit live iCloud. Primary for user commitments, assistant for context. For a quiet informational date, check for an existing entry, use role=assistant and free=true, without a reminder. Use ISO times with offset or all-day dates, end exclusive. Infer duration from context. Use id for edits and scope for recurring. Cancel keeps a visible free event. Restore reinstates it. Delete removes it.",
    ),
    "contact_card": (
        Contact,
        "Edit live iCloud vCard. Use id for update/delete. Changes have field and value, optional label (home/work/cell), previous to replace a specific value, empty value to remove. Fields: "
        + ", ".join(tools_contacts.FIELDS)
        + ". Use --MM-DD or YYYY-MM-DD birthdays, photo workspace path, structured_name family;given;additional;prefix;suffix.",
    ),
}


def catalog():
    def compact(data):
        if isinstance(data, dict):
            if "$ref" in data:
                return compact(defs[data["$ref"].split("/")[-1]])
            if "anyOf" in data:
                choices = [compact(t) for t in data["anyOf"] if t["type"] != "null"]
                return choices[0] if len(choices) == 1 else {"anyOf": choices}
            return {
                k: compact(v)
                for k, v in data.items()
                if k not in ("$defs", "title", "default") or isinstance(v, dict)
            }
        return data

    result = []
    for name, (model, description) in SPECS.items():
        schema = model.model_json_schema()
        defs = schema.pop("$defs", {})
        result.append({"name": name, "description": description, "parameters": compact(schema)})
    return result


# Retain only enough information to re-open the exact provider record. Versioned
# DAV references prevent a later search from silently changing a write target.
LOCATION = {
    "mail": (
        "provider",
        "account",
        "folder",
        "validity",
        "mailUID",
        "messageID",
        "outgoing",
        "isDraft",
    ),
    "event": ("resource", "uid", "etag", "role", "recurrence"),
    "contact": ("resource", "uid", "etag"),
}


def remember(db, rows):
    from .subscriptions import block_key

    with db.db() as c:
        blocked = {r[0] for r in c.execute("SELECT sender_id FROM blocked_senders")}
    for row in rows:
        if row["kind"] == "mail" and row["meta"].get("address") and row["meta"].get("account"):
            row["meta"]["blocked"] = block_key(row) in blocked
    pointers = []
    for row in rows:
        kind = row["kind"]
        if kind not in LOCATION:
            continue
        meta = {key: row["meta"].get(key) for key in LOCATION[kind]}
        pointers.append((row["id"], kind, row["date"], json.dumps(meta)))
    if pointers:
        with db.db() as conn:
            conn.executemany(
                "INSERT OR REPLACE INTO source_references(id,kind,date,locator) VALUES(?,?,?,?)",
                pointers,
            )
            conn.execute("""DELETE FROM source_references WHERE id IN
                (SELECT id FROM source_references ORDER BY rowid DESC LIMIT -1 OFFSET 5000)""")


def lookup(db, key):
    with db.db() as conn:
        hit = conn.execute(
            "SELECT id,kind,date,locator FROM source_references WHERE id=?", (key,)
        ).fetchone()
    if hit:
        return {
            "id": hit["id"],
            "kind": hit["kind"],
            "date": hit["date"],
            "meta": json.loads(hit["locator"]),
        }
    return db.get(key)


def item(db, key):
    ref = lookup(db, key)
    if not ref or ref["kind"] not in {*LOCATION, "message"}:
        raise MailError("Search for the item again.")
    return ref


def event_rows(cfg, query, start, end):
    zone = ZoneInfo(cfg.get("timezone", "UTC"))
    today = datetime.now(zone).date()
    start = start or min(today - timedelta(days=90), (end or today) - timedelta(days=90))
    end = end or max(today + timedelta(days=366), start + timedelta(days=366))
    for row in mail.agenda(cfg, start, end):
        m = row["meta"]
        if (
            query.casefold()
            in " ".join(
                [row["title"], row["body"], m.get("notes", ""), *m.get("people", [])]
            ).casefold()
        ):
            row["id"] = mail.identifier(row["id"], m.get("etag"))
            yield row


def message_sync(home, db, sources):
    from .setup import config

    sync = {}
    warnings = []
    for service in ("WhatsApp", "Telegram"):
        key = service.lower()
        if key not in sources:
            continue
        connected = config(home, key) is not None
        with db.db() as conn:
            row = conn.execute("SELECT last,status FROM sync WHERE source=?", (service,)).fetchone()
            recovery = conn.execute(
                "SELECT status FROM sync WHERE source=?", (service + " history",)
            ).fetchone()
            coverage = conn.execute(
                """SELECT count(*) AS messages, min(date) AS earliest, max(date) AS newest,
                   count(json_extract(meta,'$.media')) AS attachments,
                   count(json_extract(meta,'$.media.path')) AS downloaded
                   FROM messages WHERE kind='message' AND source=?""",
                (service,),
            ).fetchone()
        last, status = row if row else (None, "No sync recorded")
        stale = (
            not connected
            or status != "Receiving"
            or not last
            or (datetime.now(UTC) - datetime.fromisoformat(last) > timedelta(minutes=15))
        )
        sync[key] = {
            "connected": connected,
            "status": status if connected else "Disconnected",
            "last_sync": last,
            "stale": stale,
            "history_available": dict(coverage) if connected else None,
        }
        if connected and recovery:
            sync[key]["history_recovery"] = recovery[0]
        if not connected:
            if len(sources) == 1:
                warnings.append(service + " is disconnected. Connect it in setup.")
        elif stale:
            reason = status if status != "Receiving" else "No recent sync confirmation"
            warnings.append(service + " · " + reason + ". Stored results may be incomplete.")
    return sync, warnings


def messages(db, service, query, start, end, count):
    filters = ["kind='message'", "source=?"]
    values = [service]
    if query.strip():
        # Match across sender, group, caption and attachment. SQLite lower() is ASCII-only.
        words = query.casefold().split()
        filters.append("""matches(title || ' ' || body || ' ' ||
            coalesce(json_extract(meta,'$.speaker'),'') || ' ' ||
            coalesce(json_extract(meta,'$.sender_phone'),'') || ' ' ||
            coalesce(json_extract(meta,'$.conversation_phone'),'') || ' ' ||
            coalesce(json_extract(meta,'$.conversation_username'),'') || ' ' ||
            coalesce(json_extract(meta,'$.contact_name'),'') || ' ' ||
            coalesce(json_extract(meta,'$.media.mime'),''))""")
    if start:
        filters.append("date>=?")
        values.append(start.isoformat())
    if end:
        filters.append("date<?")
        values.append(end.isoformat())
    with db.db() as conn:
        if query.strip():

            def matches(text):
                content = text.casefold()
                return all(word in content for word in words)

            conn.create_function("matches", 1, matches)
        return [
            db.unpack(row)
            for row in conn.execute(
                "SELECT * FROM messages WHERE "
                + " AND ".join(filters)
                + " ORDER BY date DESC,id LIMIT ?",
                (*values, count),
            )
        ]


def memory_row(key, data):
    return {
        "id": "memory-" + key,
        "kind": "memory",
        "source": "Notebook",
        "title": data["title"],
        "date": data["date"],
        "body": data["body"] if "body" in data else data["preview"],
        "meta": {"linked": key, "folder": data["folder"], "revision": data.get("revision")},
    }


def notebook(home, query, start=None, end=None):
    for page_data in memory.listing(home / "memory", query.strip()):
        if start and page_data["date"] < start.isoformat():
            continue
        if end and page_data["date"] >= end.isoformat():
            continue
        yield memory_row(page_data["id"], page_data)


def bok_matches(db, query, sources, start, end, count):
    for kind in sorted(sources):
        yield from db.search(
            query,
            kind,
            count,
            0,
            model=True,
            start=start and start.isoformat(),
            end=end and end.isoformat(),
        )


def remote(home, db, query, sources, provider, folder, start, end, count):
    jobs = {}
    if "memory" in sources:
        jobs["Notebook"] = (notebook, home, query, start, end)
    if local := sources.intersection({"chat", "saved", "discovery"}):
        jobs["Bok"] = (bok_matches, db, query, local, start, end, count)
    providers = mailbox.configured(home)
    if "mail" in sources:
        for name in [provider] if provider else providers:
            jobs[name] = (tools_mail.scan, home, name, query, folder, start, end, count)
    for service in ("WhatsApp", "Telegram"):
        if service.lower() in sources:
            jobs[service] = (messages, db, service, query, start, end, count)
    if "icloud" in providers and sources.intersection({"calendar", "contacts"}):
        cfg = mailbox.account(home, "icloud")
        if "calendar" in sources:
            jobs["calendar"] = (event_rows, cfg, query, start, end)
        if "contacts" in sources and (cfg.get("addressbook_url") or len(sources) == 1):
            jobs["contacts"] = (tools_contacts.contacts, cfg, query)
    if not jobs:
        return [], ["This source is not connected. Check setup."]

    def run(job):
        func, *args = job
        return list(func(*args))

    items = []
    errors = []
    with ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        futures = {source: pool.submit(run, job) for source, job in jobs.items()}
        for name, future in futures.items():
            try:
                items.extend(future.result())
            except Exception as exc:  # noqa: BLE001 - report individual source failures privately
                reason = (
                    str(exc)
                    if isinstance(exc, MailError)
                    else "Search failed. Check the connection."
                )
                errors.append(f"{name} · {reason}")
    return items, errors


def page(rows, limit, offset, query):
    term = query.strip().casefold()
    rows.sort(
        key=lambda row: (
            # A chat name repeats on every message. Don't let it flood the first page.
            bool(term) and row["kind"] != "message" and row["title"].strip().casefold() == term,
            row["date"],
            row["id"],
        ),
        reverse=True,
    )
    if term and len({row["kind"] for row in rows}) > 1:
        # Keep one lead per source on broad searches, even after a busy inbox returns.
        leads, rest = {}, []
        for row in rows:
            key = (row["kind"], row["source"] if row["kind"] == "message" else "")
            if key in leads:
                rest.append(row)
            else:
                leads[key] = row
        rows = [*leads.values(), *rest]
    return rows[offset : offset + limit]


def reply_parents(db, rows):
    """Resolve only the replies on this page, with one indexed lookup per distinct id."""
    keys = {r["meta"]["reply"] for r in rows if r["kind"] == "message" and r["meta"].get("reply")}
    if not keys:
        return {}
    with db.db() as conn:
        return {
            r["id"]: db.unpack(r)
            for r in conn.execute(
                "SELECT * FROM messages WHERE kind='message' AND id IN (SELECT value FROM json_each(?))",
                (json.dumps(list(keys)),),
            )
        }


def same_conversation(row, parent):
    return (
        parent is not None
        and parent["kind"] == "message"
        and parent["source"] == row["source"]
        and bool(row["meta"].get("chat"))
        and parent["meta"].get("chat") == row["meta"]["chat"]
    )


def speaker(meta):
    return (
        "me" if meta.get("outgoing") or meta.get("self_chat") else meta.get("speaker") or "unknown"
    )


def brief(row, chars=320, offset=0, *, parents=None):
    meta = row["meta"]
    public = (
        "provider",
        "folder",
        "sender",
        "to",
        "cc",
        "outgoing",
        "seen",
        "flagged",
        "blocked",
        "isDraft",
        "files",
        "truncated",
        "role",
        "location",
        "end",
        "status",
        "people",
        "invitation",
        "recurrence",
        "speaker",
        "sender_phone",
        "conversation_phone",
        "conversation_username",
        "contact_name",
        "self_chat",
        "group",
        "media",
        "revision",
        "link",
        "hook",
        "why",
    )
    result = {k: row[k] for k in ("id", "kind", "title", "source", "date")}
    result.update({k: meta[k] for k in public if meta.get(k) is not None})
    if row["kind"] == "message":
        result["speaker"] = speaker(meta)
        parent = (parents or {}).get(meta.get("reply"))
        if same_conversation(row, parent):
            result["reply"] = parent["id"]
            result["in_reply_to"] = {
                "speaker": speaker(parent["meta"]),
                "text": parent["body"][: min(chars, 4000)],
            }
        elif quote := meta.get("quote"):
            result["in_reply_to"] = {"speaker": "unknown", "text": quote[: min(chars, 4000)]}
        if meta.get("media"):
            result["media"] = {
                k: v for k, v in meta["media"].items() if k not in ("sha256", "visual")
            }
    text = row["body"]
    if meta.get("notes"):
        text += "\n" + meta["notes"]
    result["body"] = text[offset : offset + chars]
    if len(text) > offset + chars:
        result["next_offset"] = offset + chars
    return result


def search(
    home,
    db,
    query="",
    source="all",
    provider=None,
    folder=None,
    start=None,
    end=None,
    limit=10,
    offset=0,
):
    selected = set(source) if isinstance(source, list) else {source}
    if "all" in selected and len(selected) > 1:
        raise MailError("Choose all or individual sources.")
    sources = set(get_args(Source)) - {"all"} if selected == {"all"} else selected
    if provider or folder:
        if selected not in ({"all"}, {"mail"}):
            raise MailError("Provider and folder are for mail only.")
        sources = {"mail"}

    def boundary(value):
        if not value:
            return None
        try:
            if len(value) == 10:
                return date.fromisoformat(value)
            if sources <= {"whatsapp", "telegram"}:
                instant = datetime.fromisoformat(value)
                if instant.tzinfo is None:
                    from . import setup

                    instant = instant.replace(tzinfo=ZoneInfo(setup.load(home)["timezone"]))
                return instant.astimezone(UTC)
        except ValueError:
            pass
        raise MailError("Use YYYY-MM-DD dates, with end the day after the last day. Omit times.")

    first, last = boundary(start), boundary(end)
    if isinstance(first, datetime) or isinstance(last, datetime):

        def instant(value):
            return (
                datetime.combine(value, datetime.min.time(), UTC) if type(value) is date else value
            )

        first, last = instant(first), instant(last)
    if first and last and first >= last:
        raise MailError("End must be after start.")
    sync, warnings = message_sync(home, db, sources)
    sources.difference_update(key for key, state in sync.items() if not state["connected"])
    rows, errors = (
        remote(home, db, query, sources, provider, folder, first, last, limit + offset + 1)
        if sources
        else ([], [])
    )
    items = page(rows, limit, offset, query)
    remember(db, items)
    parents = reply_parents(db, items)
    return {
        "items": [brief(row, parents=parents) for row in items],
        "next_offset": offset + limit if len(rows) > offset + limit else None,
        "errors": errors + warnings,
        "sync": sync,
    }


def library_dates(home, db, start, end):
    rows = [row for row in db.dates(start.isoformat(), end.isoformat()) if row["kind"] != "event"]
    if "icloud" in mailbox.configured(home):
        try:
            events = list(event_rows(mailbox.account(home, "icloud"), "", start, end))
        except MailError:
            raise
        except Exception:  # noqa: BLE001 - avoid including provider details
            raise MailError("Could not read the live calendar. Check the connection.") from None
        remember(db, events)
        rows.extend(events)
    return sorted(rows, key=lambda r: r["date"])


def local_matches(db, query, kind, count):
    if kind in ("", "attach", "message"):
        rows = []
        for service in ("WhatsApp", "Telegram"):
            rows.extend(messages(db, service, query, None, None, count))
        if kind == "message":
            return rows
        with db.db() as conn:
            kinds = {x[0] for x in conn.execute("SELECT DISTINCT kind FROM library")}
        kinds = kinds & {"saved", "discovery", "workout"} if kind else kinds | {"chat"}
        for category in sorted(kinds - LOCATION.keys() - {"message"}):
            rows.extend(
                r
                for r in db.search(query, category, count, 0)
                if not (category == "discovery" and r["meta"].get("state") == "saved")
            )
        return rows
    return db.search(query, kind, count, 0)


def library_sources(home, kind, query):
    configured = mailbox.configured(home)
    sources = []
    if kind == "memory" or (not kind and query.strip()):
        sources.append("Notebook")
    if kind not in ("mail", "event", "contact", "memory"):
        sources.append("Bok")
    if kind in ("", "mail", "attach"):
        sources.extend(configured)
    if "icloud" in configured:
        if kind in ("", "event", "attach"):
            sources.append("calendar")
        if kind == "contact" or (query and not kind):
            sources.append("contacts")
    return sources


def source_rows(home, db, query, kind, count, source, cancelled, preview=None):
    if source == "Notebook":
        return list(notebook(home, query))
    if source == "Bok":
        return local_matches(db, query, kind, count)
    if source in mailbox.HOSTS:
        return list(
            tools_mail.scan(
                home,
                source,
                query,
                None,
                None,
                None,
                count,
                recent=not query,
                cancelled=cancelled,
                preview=preview,
            )
        )
    cfg = mailbox.account(home, "icloud")
    if source == "contacts":
        return list(tools_contacts.contacts(cfg, query))
    return [
        r
        for r in event_rows(cfg, query, None, None)
        if query or kind == "event" or r["date"][:10] <= datetime.now(UTC).date().isoformat()
    ]


async def search_pages(home, db, query, kind, limit, offset):
    """Replace provisional mail hits with the same live scan's complete result."""
    pending = library_sources(home, kind, query)
    cancelled = threading.Event()
    updates = asyncio.Queue()
    loop = asyncio.get_running_loop()

    async def run(source):
        def preview(items):
            if not cancelled.is_set():
                loop.call_soon_threadsafe(updates.put_nowait, (source, items, False, None))

        try:
            rows = await asyncio.to_thread(
                source_rows, home, db, query, kind, limit + offset, source, cancelled, preview
            )
            updates.put_nowait((source, rows, True, None))
        except Exception as exc:  # noqa: BLE001 - isolate and redact remote failures
            reason = (
                str(exc) if isinstance(exc, MailError) else "Search failed. Check the connection."
            )
            updates.put_nowait((source, [], True, source + " · " + reason))

    jobs = [asyncio.create_task(run(s)) for s in pending]
    grouped = {}
    errors = []
    try:
        if not jobs:
            yield {"items": [], "pending": [], "errors": []}
        while pending:
            source, items, finished, error = await updates.get()
            if source not in pending:
                continue
            if finished:
                pending.remove(source)
            if error:
                errors.append(error)
            grouped[source] = items
            rows = [row for group in grouped.values() for row in group]
            results = page(rows, limit, offset, query)
            await asyncio.to_thread(remember, db, results)
            yield {"items": results, "pending": list(pending), "errors": list(errors)}
    finally:
        cancelled.set()
        for job in jobs:
            job.cancel()
        await asyncio.gather(*jobs, return_exceptions=True)


def library_search(home, db, query, kind, limit, offset):
    rows = []
    sources = library_sources(home, kind, query)
    with ThreadPoolExecutor(max_workers=max(1, len(sources))) as pool:
        jobs = {
            source: pool.submit(source_rows, home, db, query, kind, limit + offset, source, None)
            for source in sources
        }
        for source, job in jobs.items():
            try:
                rows.extend(job.result())
            except Exception:  # noqa: BLE001 - private transport diagnostics
                raise MailError(source + " · Search failed. Check the connection.") from None
    results = page(rows, limit, offset, query)
    remember(db, results)
    return results


def fetch(home, ref, *, full=False):
    kind = ref["kind"]
    if kind == "mail" and ref["meta"].get("provider"):
        cfg = mailbox.account(home, ref["meta"]["provider"])
        with mailbox.session(home, cfg) as client:
            return tools_mail.current(client, cfg, ref, full=full)
    if kind in ("event", "contact") and ref["meta"].get("resource"):
        cfg = mailbox.account(home, "icloud")
        with organize.session(cfg) as client:
            if kind == "event":
                return organize.read_event(client, cfg, ref)
            return tools_contacts.read_card(home, client, cfg, ref)
    return ref


def library_item(home, db, id):
    ref = lookup(db, id)
    if not ref:
        return None
    try:
        if ref["kind"] == "mail" and ref["meta"].get("provider"):
            row = tools_mail.reopen(home, db, ref)
            db.put([row])
            return row
        return fetch(home, ref, full=True)
    except MailError:
        raise
    except Exception:  # noqa: BLE001 - provider exceptions can include personal data
        raise MailError("Could not reopen this item. Check the connection.") from None


def chat_thread(db, row, offset):
    meta = row["meta"]
    with db.db() as conn:
        history = [
            db.unpack(r)
            for r in conn.execute(
                """SELECT * FROM messages WHERE kind='message' AND source=?
            AND chat_id=? AND (date,rowid)<=(?,(SELECT rowid FROM messages WHERE id=?))
            ORDER BY date DESC,rowid DESC LIMIT 20 OFFSET ?""",
                (row["source"], meta["chat"], row["date"], row["id"], offset),
            )
        ]
    history.reverse()
    if not offset and meta.get("reply") and not any(r["id"] == meta["reply"] for r in history):
        parent = db.get(meta["reply"])
        if same_conversation(row, parent):
            history.insert(0, parent)
    return history


def message_document(db, row):
    history = chat_thread(db, row, 0)
    parents = reply_parents(db, [row, *history])
    doc = brief(row, 12000, parents=parents)
    doc["earlier"] = [
        brief(entry, 500, parents=parents) for entry in history if entry["id"] != row["id"]
    ]
    return doc


def media_matches(db, row):
    """Find identical files and likely visual matches. A match does not establish authorship."""
    media = row["meta"]["media"]
    if not (media.get("sha256") or media.get("visual")):
        return {"status": "No content fingerprint available", "items": []}
    hits = []
    with db.db() as conn:
        for record in conn.execute(
            """SELECT * FROM messages WHERE kind='message' AND id<>?
            AND json_extract(meta,'$.media') IS NOT NULL ORDER BY date DESC""",
            (row["id"],),
        ):
            other = db.unpack(record)
            candidate = other["meta"]["media"]
            if media.get("sha256") and media["sha256"] == candidate.get("sha256"):
                label = "Same file"
            elif (
                media.get("visual")
                and candidate.get("visual")
                and (int(media["visual"], 16) ^ int(candidate["visual"], 16)).bit_count() <= 5
            ):
                label = "Possible visual match, verify both originals"
            else:
                continue
            hits.append((label, other))
    hits.sort(key=lambda hit: hit[0] != "Same file")
    hits = hits[:10]
    parents = reply_parents(db, [row for _, row in hits])
    return {
        "status": "Only fingerprinted attachments compared. Sender may have forwarded it.",
        "items": [{"match": label, **brief(hit, parents=parents)} for label, hit in hits],
    }


def readable(home, db, key):
    if key.startswith("memory-"):
        page_id = key.removeprefix("memory-")
        try:
            return memory_row(page_id, memory.read(home, page_id))
        except ValueError:
            raise MailError("Notebook page not found. Search again.") from None
    if key.startswith("chat-"):
        with db.db() as conn:
            hit = next(db.chats.matching(conn, "", 1, model=True, turn=key[5:]), None)
            if not hit:
                raise MailError("Chat is no longer available.")
            return db.unpack(hit)
    ref = lookup(db, key)
    if not ref or ref["kind"] not in {*LOCATION, "message", "saved", "discovery"}:
        raise MailError("Search for the item again.")
    if ref["kind"] == "discovery" and ref["meta"].get("state") in ("dismissed", "saved"):
        raise MailError("Discovery is no longer available.")
    return ref


def open_item(home, db, id, thread=False, part=None, offset=0):
    ref = readable(home, db, id)
    if part is not None and thread:
        raise MailError("Choose a thread or one attachment.")
    if thread:
        if ref["kind"] == "message":
            rows = chat_thread(db, ref, offset)
        elif ref["kind"] == "mail":
            cfg = mailbox.account(home, ref["meta"]["provider"])
            with mailbox.session(home, cfg) as client:
                row = tools_mail.current(client, cfg, ref)
                rows = mailbox.conversation(client, cfg, row, for_model=True)[offset : offset + 20]
            remember(db, rows)
        else:
            raise MailError("Only messages and mail have threads.")
        parents = reply_parents(db, rows)
        return {
            "items": [brief(r, 1200, parents=parents) for r in rows],
            "next_offset": offset + 20 if len(rows) >= 20 else None,
        }
    if part is not None:
        if ref["kind"] == "mail":
            if archived := archive.stored_mail_part(db, ref, part):
                return tools_mail.export_native(home, archived)
            cfg = mailbox.account(home, ref["meta"]["provider"])
            with mailbox.session(home, cfg) as client:
                return tools_mail.export_part(home, client, cfg, ref, part)
        if ref["kind"] == "contact" and part == 0:
            cfg = mailbox.account(home, "icloud")
            with organize.session(cfg) as client:
                return tools_contacts.read_card(home, client, cfg, ref, photo=True)
        raise MailError("Choose a listed attachment.")
    row = fetch(home, ref, full=True)
    result = brief(row, 16000, offset, parents=reply_parents(db, [row]))
    if row["kind"] == "message" and row["meta"].get("media"):
        result["media_matches"] = media_matches(db, row)
    if row["kind"] == "contact":
        result["fields"] = row["meta"]["fields"]
    return result


def execute(home, db, name, args):
    """Perform one model call. Never expose credentials or raw server diagnostics."""
    if name not in SPECS:
        raise MailError("Unknown source tool.")
    try:
        kwargs = SPECS[name][0].model_validate(args).model_dump(exclude_none=True)
    except ValidationError as exc:
        failed = ", ".join(".".join(map(str, r["loc"])) for r in exc.errors())
        raise MailError("Check arguments for " + name + ": " + failed) from None
    try:
        if name == "search_sources":
            return search(home, db, **kwargs)
        if name == "open_item":
            return open_item(home, db, **kwargs)
        if name == "mailbox_info":
            return tools_mail.mailbox_info(home, **kwargs)
        if name == "change_mail":
            return tools_mail.change(home, db, item(db, kwargs.pop("id")), **kwargs)
        if name == "save_draft":
            reply_to = kwargs.pop("reply_to", None)
            reply = item(db, reply_to) if reply_to else None
            return tools_mail.save(home, reply=reply, **kwargs)
        key = kwargs.pop("id", None)
        ref = item(db, key) if key else None
        cfg = mailbox.account(home, "icloud")
        with organize.session(cfg) as client:
            if name == "calendar_event":
                return organize.event_edit(client, cfg, ref=ref, **kwargs)
            return tools_contacts.contact_edit(home, client, cfg, ref=ref, **kwargs)
    except MailError:
        raise
    except Exception:  # noqa: BLE001 - provider exceptions can include personal data
        raise MailError(
            "Source operation failed. Recheck the live source before retrying."
        ) from None
