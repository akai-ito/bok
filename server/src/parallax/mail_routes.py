"""Owner-only mailbox operations. Reading a message cannot write to a provider."""

from contextlib import contextmanager
from datetime import datetime
from threading import Lock
from typing import Literal

from fastapi import HTTPException
from pydantic import BaseModel, Field

from . import mail_drafts as drafts
from . import mailbox as mail
from . import subscriptions
from .mail import envelope, identifier


class Search(BaseModel):
    provider: str
    folder: str = Field(min_length=1, max_length=512)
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


class Reply(BaseModel):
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
    changes = Lock()

    def message(key, allow_moved=False):
        row = db.get(key)
        if not row or row["kind"] != "mail" or not row["meta"].get("provider"):
            raise HTTPException(404, "Find this message in the connected account.")
        if row["meta"].get("movedTo") and not allow_moved:
            raise HTTPException(409, "This message moved. Find it in its new folder.")
        return row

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
            anchor = message(query.before, allow_moved=True) if query.before else None
            rows = mail.matches(client, cfg, query.folder, criteria, 30, anchor)
            db.put(rows)
            return rows

    @app.post("/v1/mail/{key}/thread")
    def thread(key: str):
        row = message(key)
        if not row["meta"].get("messageID"):
            raise HTTPException(409, "This message has no thread identifier.")
        with connect(home, row["meta"]["provider"]) as (client, cfg):
            rows = mail.conversation(client, cfg, row)
            db.put(rows)
            return rows

    @app.post("/v1/mail/{key}/full")
    def full(key: str):
        with changes:
            row = message(key)
            with connect(home, row["meta"]["provider"]) as (client, cfg):
                uid = mail.check_origin(client, cfg, row)
                raw = drafts.raw_message(client, uid)
                loaded = envelope(raw, uid, datetime.fromisoformat(row["date"]))
                if loaded["meta"]["messageID"] != row["meta"]["messageID"]:
                    raise mail.MailError("The exact message could not be verified.")
                row["body"] = loaded["body"]
                row["meta"].update(loaded["meta"])
                db.put([row])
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
        with connect(home, row["meta"]["provider"]) as (client, cfg):
            parts = drafts.parts(drafts.original(client, cfg, row))
            if number not in parts:
                raise HTTPException(404)
            return drafts.attachment(parts[number])

    @app.post("/v1/mail/{key}/action")
    def action(key: str, request: Action):
        with changes:
            row = message(key, allow_moved=request.action == "unblock")
            with connect(home, row["meta"]["provider"]) as (client, cfg):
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
                        """UPDATE records SET kind='mailbox',source='Mailbox drafts'
                      WHERE id=? AND kind='draft' AND body=? AND date=?""",
                        (key, draft["body"], draft["date"]),
                    ).rowcount
                if not saved:
                    raise HTTPException(
                        409, "Saved to Mail, but Bok changed during the save. Review both copies."
                    )
                return result
