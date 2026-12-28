"""Shared source tools. A search caches locators, never a searchable mail replica."""

import json
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime, timedelta
from typing import Literal
from zoneinfo import ZoneInfo

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from . import mail, mailbox, organize, tools_contacts, tools_mail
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


class Args(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Search(Args):
    query: str = Field(default="", max_length=500)
    source: Literal["all", "mail", "calendar", "contacts", "whatsapp", "telegram"] = "all"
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
        "Search connected sources live, including IMAP sent and received, or synced WhatsApp and Telegram. Use simple literal text or empty query. Optional YYYY-MM-DD start inclusive, end exclusive. Default calendar window -90 to +366 days. Use returned ids and check errors and sync freshness. Messaging searches stored history.",
    ),
    "open_item": (
        Open,
        "Open a result or trigger id. thread=true follows actual email headers or nearby chat messages. part exports an original mail attachment to the workspace, or 0 for a contact photo. offset pages body characters or thread items.",
    ),
    "mailbox_info": (Info, "List live folders, addresses, aliases and change access."),
    "change_mail": (
        Change,
        "Set read and flagged independently. Optional one destination: archive, trash or an exact existing folder. Block also trashes. One-click unsubscribe needs a signed allowed host. Save replies before moving.",
    ),
    "save_draft": (
        Draft,
        "Save and verify in IMAP Drafts, never send. Use reply_to=email id with optional reply_all and original part numbers, OR to/cc arrays and subject for a new email. files are workspace paths. Configured signatures are automatic.",
    ),
    "calendar_event": (
        Calendar,
        "Edit live iCloud. Primary for user commitments, assistant for context. Use ISO times with offset or all-day dates, end exclusive. Infer duration from context. Use id for edits and scope for recurring. Cancel keeps a visible free event. Restore reinstates it. Delete removes it.",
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
                return compact(next(t for t in data["anyOf"] if t["type"] != "null"))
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
        blocked = {
            r[0] for r in c.execute("SELECT key FROM preferences WHERE key LIKE 'blocked.%'")
        }
    for row in rows:
        if row["kind"] == "mail" and row["meta"].get("address") and row["meta"].get("account"):
            row["meta"]["blocked"] = block_key(row) in blocked
    pointers = []
    for row in rows:
        kind = row["kind"]
        if kind not in LOCATION:
            continue
        meta = {key: row["meta"].get(key) for key in LOCATION[kind]}
        pointers.append(
            (
                "source." + row["id"],
                json.dumps({"id": row["id"], "kind": kind, "date": row["date"], "meta": meta}),
            )
        )
    if pointers:
        with db.db() as conn:
            conn.executemany("INSERT OR REPLACE INTO preferences VALUES(?,?)", pointers)
            conn.execute("""DELETE FROM preferences WHERE key IN
                (SELECT key FROM preferences WHERE key GLOB 'source.*' ORDER BY rowid DESC LIMIT -1 OFFSET 5000)""")


def lookup(db, key):
    with db.db() as conn:
        hit = conn.execute(
            "SELECT value FROM preferences WHERE key=?", ("source." + key,)
        ).fetchone()
    return json.loads(hit[0]) if hit else db.get(key)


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
        }
        if not connected:
            if len(sources) == 1:
                warnings.append(service + " is disconnected. Connect it in setup.")
        elif stale:
            reason = status if status != "Receiving" else "No recent sync confirmation"
            warnings.append(service + " · " + reason + ". Stored results may be incomplete.")
    return sync, warnings


def messages(db, service, query, start, end, count):
    filters = [
        "kind='message'",
        "source=?",
        "instr(lower(title||' '||body||' '||coalesce(json_extract(meta,'$.speaker'),'')),lower(?))>0",
    ]
    values = [service, query]
    if start:
        filters.append("date>=?")
        values.append(start.isoformat())
    if end:
        filters.append("date<?")
        values.append(end.isoformat())
    with db.db() as conn:
        return [
            db.unpack(row)
            for row in conn.execute(
                "SELECT * FROM records WHERE "
                + " AND ".join(filters)
                + " ORDER BY date DESC,id LIMIT ?",
                (*values, count),
            )
        ]


def remote(home, db, query, sources, provider, folder, start, end, count):
    jobs = {}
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
    with ThreadPoolExecutor(max_workers=min(len(jobs), 7)) as pool:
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


def page(rows, limit, offset):
    rows.sort(key=lambda row: (row["date"], row["id"]), reverse=True)
    return rows[offset : offset + limit]


def brief(row, chars=320, offset=0):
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
        "reply",
        "quote",
        "speaker",
        "media",
    )
    result = {k: row[k] for k in ("id", "kind", "title", "source", "date")}
    result.update({k: meta[k] for k in public if meta.get(k) is not None})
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
    sources = (
        {"mail", "calendar", "contacts", "whatsapp", "telegram"} if source == "all" else {source}
    )
    if provider or folder:
        if "mail" not in sources:
            raise MailError("Provider and folder are for mail only.")
        sources = {"mail"}
    first = date.fromisoformat(start) if start else None
    last = date.fromisoformat(end) if end else None
    if first and last and first >= last:
        raise MailError("End must be after start.")
    sync, warnings = message_sync(home, db, sources)
    sources.difference_update(key for key, state in sync.items() if not state["connected"])
    rows, errors = (
        remote(home, db, query, sources, provider, folder, first, last, limit + offset)
        if sources
        else ([], [])
    )
    items = page(rows, limit, offset)
    remember(db, items)
    return {"items": [brief(row) for row in items], "errors": errors + warnings, "sync": sync}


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


def library_search(home, db, query, kind, limit, offset):
    """Mix live results with the app’s own records after owner setup."""
    if kind not in ("", "mail", "event", "contact", "attach"):
        return db.search(query, kind, limit, offset)
    count = limit + offset
    configured = mailbox.configured(home)
    sources = set()
    if configured and kind in ("", "mail", "attach"):
        sources.add("mail")
    if "icloud" in configured:
        if kind in ("", "event", "attach"):
            sources.add("calendar")
        if kind == "contact" or query and kind == "":
            sources.add("contacts")
    rows = []
    if sources:
        rows, errors = remote(home, db, query, sources, None, None, None, None, count)
        if errors:
            raise MailError(" ".join(errors))
    if kind in ("", "attach") and not query:
        rows = [
            r
            for r in rows
            if r["kind"] != "event" or r["date"][:10] <= datetime.now(UTC).date().isoformat()
        ]
    if not kind or kind == "attach":
        with db.db() as conn:
            kinds = {x[0] for x in conn.execute("SELECT DISTINCT kind FROM records")}
        kinds = kinds & {"saved", "discovery", "workout", "message"} if kind else kinds | {"chat"}
        for category in sorted(kinds - LOCATION.keys()):
            batch = db.search(query, category, count, 0)
            rows.extend(
                r
                for r in batch
                if not (category == "discovery" and r["meta"].get("state") == "saved")
            )
    results = page(rows, limit, offset)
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
        row = fetch(home, ref, full=True)
        if row["kind"] == "mail" and row["meta"].get("provider"):
            db.put([row])
        return row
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
                """SELECT * FROM records WHERE kind='message' AND source=?
            AND json_extract(meta,'$.chat')=? AND (date,rowid)<=(?,(SELECT rowid FROM records WHERE id=?))
            ORDER BY date DESC,rowid DESC LIMIT 20 OFFSET ?""",
                (row["source"], meta["chat"], row["date"], row["id"], offset),
            )
        ]
    history.reverse()
    if not offset and meta.get("reply") and not any(r["id"] == meta["reply"] for r in history):
        parent = db.get(meta["reply"])
        if (
            parent
            and parent["kind"] == "message"
            and parent["source"] == row["source"]
            and parent["meta"].get("chat") == meta["chat"]
        ):
            history.insert(0, parent)
    return history


def open_item(home, db, id, thread=False, part=None, offset=0):
    ref = item(db, id)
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
        return {
            "items": [brief(r, 1200) for r in rows],
            "next_offset": offset + 20 if len(rows) >= 20 else None,
        }
    if part is not None:
        if ref["kind"] == "mail":
            cfg = mailbox.account(home, ref["meta"]["provider"])
            with mailbox.session(home, cfg) as client:
                return tools_mail.export_part(home, client, cfg, ref, part)
        if ref["kind"] == "contact" and part == 0:
            cfg = mailbox.account(home, "icloud")
            with organize.session(cfg) as client:
                return tools_contacts.read_card(home, client, cfg, ref, photo=True)
        raise MailError("Choose a listed attachment.")
    row = fetch(home, ref, full=True)
    result = brief(row, 16000, offset)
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
