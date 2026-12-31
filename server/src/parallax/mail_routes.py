"""Owner-only mailbox operations. Reading a message cannot write to a provider."""

import base64
import json
import mimetypes
from contextlib import contextmanager
from datetime import datetime
from threading import Lock
from typing import Literal

from fastapi import HTTPException
from pydantic import BaseModel, Field

from . import mail_drafts as drafts
from . import mailbox as mail
from . import subscriptions, tools_mail
from .mail import envelope, identifier


class Search(BaseModel):
    provider: str
    # Null explicitly requests this account's configured or special-use Drafts folder.
    folder: str | None = Field(min_length=1, max_length=512)
    text: str = Field(default="", max_length=256, pattern=r"^[^\x00-\x1f]*$")
    before: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")


class Action(BaseModel):
    action: Literal[
        "flag",
        "unflag",
        "read",
        "unread",
        "move",
        "archive",
        "trash",
        "block",
        "unblock",
        "unsubscribe",
    ]
    destination: str | None = None


class Upload(BaseModel):
    name: str = Field(min_length=1, max_length=180, pattern=r"^[^/\\\x00-\x1f]+$")
    data: str = Field(min_length=1, max_length=14000000)


class Reply(BaseModel):
    uploads: list[Upload] = Field(default_factory=list, max_length=10)
    reply_all: bool
    files: list[int] = Field(default_factory=list, max_length=30)
    confirmation: str | None = None


@contextmanager
def connect(home, provider):
    try:
        cfg = mail.account(home, provider)
        with mail.session(home, cfg) as client:
            yield client, cfg
    except HTTPException:
        raise
    except mail.MailError as exc:
        raise HTTPException(409, str(exc)) from None
    except Exception:  # noqa: BLE001 - never return provider diagnostics
        raise HTTPException(
            502, "Mailbox operation failed. Check the account before retrying."
        ) from None


def install(app, home, db):
    from . import archive, tools

    changes = Lock()

    def message(key, allow_moved=False, *, pointer=False):
        row = db.get(key)
        if row is None and key:
            row = tools.lookup(db, key) if pointer else tools.library_item(home, db, key)
        if not row or row["kind"] != "mail" or not row["meta"].get("provider"):
            raise HTTPException(404, "Find this message in the connected account.")
        if row["meta"].get("movedTo") and not allow_moved:
            raise HTTPException(409, "This message moved. Find it in its new folder.")
        return row

    @app.get("/v1/mail/activity")
    def activity():
        from .database.settings import attention_enabled

        with db.db() as conn:
            enabled = bool(attention_enabled(conn))
            rows = conn.execute("""SELECT a.created,a.status,a.summary,r.title,r.source FROM attention a
                LEFT JOIN mail r ON r.id=a.record WHERE r.kind='mail'
                OR json_extract(a.summary,'$.exchange.new[0].kind')='mail'
                ORDER BY a.created DESC LIMIT 30""").fetchall()
        reviews = []
        for row in rows:
            log = json.loads(row["summary"] or "{}")
            message = (log.get("exchange", {}).get("new") or [{}])[0]
            changes = []
            for action in log.get("actions", []):
                if action.get("name") not in ("save_draft", "change_mail"):
                    continue
                if not action.get("ok"):
                    changes.append("Couldn’t verify a mailbox action")
                    continue
                if action["name"] == "save_draft":
                    changes.append("Saved draft")
                    continue
                args = action.get("arguments", {})
                if args.get("read") is not None:
                    changes.append("Marked read" if args["read"] else "Marked unread")
                if args.get("flagged") is not None:
                    changes.append("Flagged" if args["flagged"] else "Unflagged")
                if dest := args.get("destination"):
                    changes.append("Moved to " + dest)
                if sender := args.get("sender_action"):
                    changes.append("Sender action · " + sender)
            reviews.append(
                {
                    "date": row["created"],
                    "status": row["status"],
                    "title": message.get("title") or row["title"] or "Mail",
                    "source": message.get("source") or row["source"] or "Mailbox",
                    "actions": changes,
                }
            )
        return {"enabled": enabled, "reviews": reviews}

    @app.get("/v1/mail/accounts")
    def accounts():
        return [{"id": p, "title": mail.NAMES[p]} for p in mail.configured(home)]

    @app.post("/v1/mail/folders")
    def folders(provider: str):
        with connect(home, provider) as (client, _):
            return sorted(mail.folders(client), key=str.casefold)

    @app.post("/v1/mail/search")
    def search(query: Search):
        with connect(home, query.provider) as (client, cfg):
            criteria = ["TEXT", query.text] if query.text else ["ALL"]
            anchor = tools.lookup(db, query.before) if query.before else None
            if query.before and (not anchor or anchor["kind"] != "mail"):
                raise mail.MailError("Start this search again.")
            rows = mail.matches(client, cfg, query.folder, criteria, 30, anchor)
            tools.remember(db, rows)
            return rows

    @app.post("/v1/mail/{key}/thread")
    def thread(key: str):
        row = message(key)
        if not row["meta"].get("messageID"):
            raise HTTPException(409, "This message has no thread identifier.")
        with connect(home, row["meta"]["provider"]) as (client, cfg):
            rows = mail.conversation(client, cfg, row)
            tools.remember(db, rows)
            return rows

    @app.post("/v1/mail/{key}/full")
    def full(key: str):
        with changes:
            # A live search stores a pointer. Reopen it only once, in the same session
            # used to verify the UID, folder and Message-ID before rendering.
            ref = message(key, pointer=True)
            with connect(home, ref["meta"]["provider"]) as (client, cfg):
                row = tools_mail.current(client, cfg, ref, full=True, reading=True)
                blocks = row["meta"].pop("mailBlocks", None)
                tools.remember(db, [row])
                db.put([row])
                if blocks is not None:
                    row["meta"]["mailBlocks"] = blocks
                return row

    @app.post("/v1/mail/{key}/files")
    def attachments(key: str):
        row = message(key)
        with connect(home, row["meta"]["provider"]) as (client, cfg):
            parts = drafts.parts(drafts.original(client, cfg, row))
            return [
                {
                    "part": number,
                    "name": p.get_filename() or p.get_content_type(),
                    "mime": p.get_content_type(),
                }
                for number, p in parts.items()
            ]

    @app.post("/v1/mail/{key}/files/{number}")
    def preview(key: str, number: int):
        row = message(key)
        if part := archive.stored_mail_part(db, row, number):
            return drafts.attachment(part)
        with connect(home, row["meta"]["provider"]) as (client, cfg):
            parts = drafts.parts(drafts.original(client, cfg, row))
            if number not in parts:
                raise HTTPException(404)
            return drafts.attachment(parts[number])

    @app.post("/v1/mail/{key}/action")
    def action(key: str, request: Action):
        with changes:
            row = message(key, allow_moved=request.action == "unblock")
            if request.action in {"move", "trash", "archive", "block"} and mail.pending_reply(
                db, row
            ):
                raise HTTPException(
                    409, "Save or dismiss the pending reply before moving this email."
                )
            with connect(home, row["meta"]["provider"]) as (client, cfg):
                if request.action in {"block", "trash"} and not row["meta"].get("seen"):
                    mail.apply_action(client, cfg, row, "read")
                if request.action in {"block", "unblock", "unsubscribe"}:
                    result = subscriptions.apply(db, client, cfg, row, request.action)
                else:
                    result = mail.apply_action(
                        client, cfg, row, request.action, request.destination
                    )
                db.put([result])
                return result

    @app.post("/v1/mail/{key}/reply")
    def reply(key: str, request: Reply):
        with changes:
            draft = db.get(key)
            if not draft or draft["kind"] != "draft":
                raise HTTPException(409, "This draft is no longer waiting for review.")
            row = message(draft["meta"].get("origin"))
            with connect(home, row["meta"]["provider"]) as (client, cfg):
                letter = drafts.original(client, cfg, row)
                msg = drafts.compose(cfg, letter, draft, request.reply_all, request.files)
                if sum(len(f.data) for f in request.uploads) > 14000000:
                    raise HTTPException(413, "Files exceed 10 MiB.")
                for upload in request.uploads:
                    try:
                        data = base64.b64decode(upload.data, validate=True)
                    except ValueError:
                        raise HTTPException(422, "Invalid file data.") from None
                    mime = mimetypes.guess_type(upload.name)[0] or "application/octet-stream"
                    msg.add_attachment(
                        data,
                        maintype=mime.split("/")[0],
                        subtype=mime.split("/")[1],
                        filename=upload.name,
                    )
                if len(msg.as_bytes()) > 30 * 1024 * 1024:
                    raise HTTPException(413, "The complete reply exceeds 30 MiB.")
                digest = identifier(key, str(drafts.fingerprint(msg)))
                if request.confirmation is None:
                    return {
                        "sender": str(msg["From"]),
                        "to": str(msg["To"]),
                        "cc": str(msg.get("Cc", "")),
                        "subject": str(msg["Subject"]),
                        "body": msg.get_body().get_content(),
                        "confirmation": digest,
                        "files": [
                            {
                                "part": i,
                                "name": p.get_filename() or p.get_content_type(),
                                "mime": p.get_content_type(),
                            }
                            for i, p in drafts.parts(letter).items()
                        ],
                    }
                if request.confirmation != digest:
                    raise HTTPException(409, "The reply changed. Review it again.")
                result = drafts.save_verified(client, cfg, msg)
                with db.db() as conn:
                    saved = conn.execute(
                        """UPDATE drafts SET kind='mailbox',source='Mailbox drafts'
                      WHERE id=? AND kind='draft' AND body=? AND date=?""",
                        (key, draft["body"], draft["date"]),
                    ).rowcount
                if not saved:
                    raise HTTPException(
                        409, "Saved to Mail, but Bok changed during the save. Review both copies."
                    )
                return result


def draft_context(home, row):
    meta = row["meta"]
    if not meta.get("messageID"):
        return []
    with connect(home, meta["provider"]) as (client, cfg):
        chain = mail.conversation(client, cfg, row, for_model=True)
        result = []
        for r in chain:
            if r["meta"]["messageID"] == meta["messageID"]:
                continue
            if r["meta"]["truncated"] or not r["meta"].get("complete"):
                raw = drafts.raw_message(client, mail.check_origin(client, cfg, r))
                r["body"] = envelope(raw, 0, datetime.fromisoformat(r["date"]), body_limit=120001)[
                    "body"
                ]
            result.append(
                {
                    "from": r["meta"]["sender"],
                    "sent_by_me": r["meta"]["outgoing"],
                    "date": r["date"],
                    "subject": r["title"],
                    "body": r["body"],
                }
            )
            if sum(len(x["body"]) for x in result) > 120000:
                raise mail.MailError("This thread exceeds the draft context limit.")
        return result
