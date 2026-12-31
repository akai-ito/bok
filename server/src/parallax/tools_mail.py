"""IMAP search and actions shared by chat and background turns."""

import json
import mimetypes
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from pathlib import Path
from queue import Empty, SimpleQueue
from threading import BoundedSemaphore, Event, Lock

from . import mail_drafts as drafts
from . import mailbox as imap
from . import subscriptions, tools_files
from .mail import envelope, envelope_id, identifier, message_id, parse_message
from .mail_format import alternatives
from .mailbox import MailError


def mailbox_info(home, provider=None):
    result = []
    for name in [provider] if provider else imap.configured(home):
        cfg = imap.account(home, name)
        with imap.session(home, cfg) as client:
            result.append(
                {
                    "provider": name,
                    "address": cfg["address"],
                    "aliases": cfg.get("aliases", []),
                    "changes": cfg.get("allow_changes") is True,
                    "folders": sorted(imap.folders(client)),
                }
            )
    return result


def folder_plan(client, cfg, query, folder, start, end, count, *, recent=False):
    """Discover the folder order once. None count means onboarding."""
    listing = imap.folders(client)
    sent = imap.special(cfg, listing, "sent")
    drafts_folder = imap.special(cfg, listing, "drafts")
    if folder and folder not in listing:
        raise MailError("Select an existing folder from mailbox_info.")
    excluded = {drafts_folder}
    if recent:
        # Filing a message removes it from Inbox. Include regular folders and
        # Archive in Recent, but leave deleted mail and junk to explicit search.
        excluded.add(cfg.get("folders", {}).get("trash"))
    elif count is None:
        excluded.add(imap.special(cfg, listing, "trash"))
    criteria = []
    if query:
        if any(ord(c) < 32 for c in query):
            raise MailError("Use one line of text for mail search.")
        criteria += ["TEXT", query]
    if start:
        criteria += ["SINCE", start]
    if end:
        criteria += ["BEFORE", end]
    if folder != drafts_folder:
        criteria.append("UNDRAFT")
    # Visit Sent and Inbox before other labels. Gmail's All Mail is last so the
    # caller learns the actual folder when the same mail has multiple labels.
    for name in sorted(
        listing, key=lambda n: (n != sent, n.upper() != "INBOX", b"\\all" in listing[n], n)
    ):
        if folder and name != folder:
            continue
        if not folder and (name in excluded or b"\\drafts" in listing[name]):
            continue
        if (count is None or recent) and listing[name] & {b"\\junk", b"\\trash"}:
            continue
        yield name, name == sent, name == drafts_folder, criteria or ["ALL"]


def selections(client, plan, query, count, *, recent=False, cancelled=None):
    """The same connection must select, search and fetch each folder."""
    for name, sent, drafts_folder, criteria in plan:
        if cancelled and cancelled.is_set():
            return
        selected = client.select_folder(name, readonly=True)
        if cancelled and cancelled.is_set():
            return
        if not selected[b"EXISTS"]:
            continue
        if recent:
            n = selected[b"EXISTS"]
            ids = client.search([f"{max(1, n - count + 1)}:{n}", *criteria])
        else:
            ids = client.search(criteria, charset=None if query.isascii() else "UTF-8")
        if cancelled and cancelled.is_set():
            return
        yield (
            name,
            selected[b"UIDVALIDITY"],
            sorted(ids, reverse=True)[:count],
            sent,
            drafts_folder,
        )


def rows(client, cfg, seen, name, validity, ids, sent, drafts_folder, *, cancelled=None):
    for i in range(0, len(ids), 40):
        if cancelled and cancelled.is_set():
            return
        batch = imap.fetch_rows(
            client, cfg, name, validity, ids[i : i + 40], sent=sent, preview=16384
        )
        for row in batch:
            m = row["meta"]
            if drafts_folder:
                m["isDraft"] = True
            elif m["isDraft"]:
                continue
            if unique(row, seen):
                yield row


def unique(row, seen):
    mid = row["meta"]["messageID"]
    if not mid:
        return True
    if mid in seen:
        return False
    seen.add(mid)
    return True


# Keep a process-wide limit on additional iCloud connections, even while typing.
_icloud_helpers = BoundedSemaphore(2)


def scan(
    home, provider, query, folder, start, end, count, *, recent=False, cancelled=None, preview=None
):
    if cancelled and cancelled.is_set():
        return
    cfg = imap.account(home, provider)
    seen = set()
    if provider != "icloud" or folder:
        with imap.session(home, cfg) as client:
            plan = folder_plan(client, cfg, query, folder, start, end, count, recent=recent)
            for selection in selections(
                client, plan, query, count, recent=recent, cancelled=cancelled
            ):
                batch = list(rows(client, cfg, seen, *selection, cancelled=cancelled))
                if batch and preview and not folder:
                    preview(batch)
                    preview = None
                yield from batch
        return

    # Authenticate the existing helper sessions while the first logs in and
    # lists folders. Each connection selects, searches and fetches its own work.
    ready = Event()
    pending = SimpleQueue()
    matches = {}
    lock = Lock()

    def merged(folders):
        emitted = set()
        for name, *_ in folders:
            for row in matches[name]:
                if unique(row, emitted):
                    yield row

    def read(client):
        nonlocal preview
        while not (cancelled and cancelled.is_set()):
            try:
                item = pending.get_nowait()
            except Empty:
                return
            selection = selections(client, [item], query, count, recent=recent, cancelled=cancelled)
            batch = [
                row
                for selected in selection
                for row in rows(client, cfg, set(), *selected, cancelled=cancelled)
            ]
            with lock:
                matches[item[0]] = batch
                # Inbox and Sent have priority over every other copy. Only
                # publish once both are known, regardless of completion order.
                if preview and len(plan) > 2 and all(p[0] in matches for p in plan[:2]):
                    if first := list(merged(plan[:2])):
                        preview(first)
                    preview = None

    def assist():
        if (cancelled and cancelled.is_set()) or not _icloud_helpers.acquire(blocking=False):
            return
        try:
            with imap.session(home, cfg) as client:
                ready.wait()
                read(client)
        finally:
            _icloud_helpers.release()

    workers = 1 if recent else 2
    with ThreadPoolExecutor(max_workers=workers) as pool:
        helpers = [pool.submit(assist) for _ in range(workers)]
        try:
            with imap.session(home, cfg) as client:
                if cancelled and cancelled.is_set():
                    return
                plan = list(
                    folder_plan(client, cfg, query, folder, start, end, count, recent=recent)
                )
                for item in plan:
                    pending.put(item)
                ready.set()
                read(client)
        finally:
            ready.set()
        for future in helpers:
            future.result()
    if not (cancelled and cancelled.is_set()):
        yield from merged(plan)


def pending_history(client, cfg, name, validity, ids, learned, seen):
    # The same letter can have different UIDs under multiple labels. Remember
    # its Message-ID even when we can skip downloading its body on this pass.
    headers = client.fetch(ids, ["FLAGS", "BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)]"])
    pending = []
    for uid in ids:
        if uid not in headers:
            raise imap.MissingMessage("A message changed during history retrieval.")
        fields = headers[uid]
        if b"\\draft" in {flag.lower() for flag in fields[b"FLAGS"]}:
            continue
        raw = fields[b"BODY[HEADER.FIELDS (MESSAGE-ID)]"]
        mid = message_id(parse_message(raw)[0])
        if envelope_id(imap.scoped_uid(cfg, name, validity, uid)) in learned:
            if mid:
                seen.add(mid)
        elif not mid or mid not in seen:
            pending.append(uid)
    return pending


def mail_history(home, provider, days, *, learned=None):
    """Close IMAP before yielding to potentially long-running learning turns."""
    cfg = imap.account(home, provider)
    since = datetime.now(UTC).date() - timedelta(days=days) if days is not None else None
    with imap.session(home, cfg) as client:
        folders = folder_plan(client, cfg, "", None, since, None, None)
        plan = list(selections(client, folders, "", None))
    seen = set()
    for name, validity, ids, sent, drafts_folder in plan:
        for offset in range(0, len(ids), 500):
            current_cfg = imap.account(home, provider)
            if current_cfg["key"] != cfg["key"]:
                raise MailError("The original mail account changed during learning.")
            history = []
            with imap.session(home, current_cfg) as client:
                if client.select_folder(name, readonly=True)[b"UIDVALIDITY"] != validity:
                    raise MailError("The mailbox changed during learning.")
                batch = ids[offset : offset + 500]
                if learned:
                    batch = pending_history(client, cfg, name, validity, batch, learned, seen)
                for row in rows(
                    client,
                    cfg,
                    seen,
                    name,
                    validity,
                    batch,
                    sent,
                    drafts_folder,
                ):
                    to = ", ".join(row["meta"]["to"]) if sent else ""
                    row["body"] = (name + " · " + to + "\n" + row["body"])[:1200]
                    history.append(row)
            yield from history


def reopen(home, db, ref):
    """Resolve a read-only library link after a move, without redirecting writes."""
    m = ref["meta"]
    cfg = imap.account(home, m["provider"])
    with imap.session(home, cfg) as client:
        try:
            return current(client, cfg, ref, full=True)
        except imap.MissingMessage:
            if not m.get("messageID") or m.get("isDraft"):
                raise
        # A search pointer predates the move. The original record may know
        # exactly which folder was used, but only the mailbox proves the new UID.
        saved = db.get(ref["id"])
        target = saved["meta"].get("movedTo") if saved else m.get("movedTo")
        listing = imap.folders(client)
        sent = imap.special(cfg, listing, "sent")
        drafts_folder = imap.special(cfg, listing, "drafts")
        for folder in sorted(listing, key=lambda f: (f != target, b"\\all" in listing[f], f)):
            if folder in {m["folder"], drafts_folder} or b"\\drafts" in listing[folder]:
                continue
            selected = client.select_folder(folder, readonly=True)
            ids = client.search(["HEADER", "Message-ID", "<" + m["messageID"] + ">"])
            if len(ids) > 30:
                raise MailError("Too many copies of this message. Search the mailbox again.")
            matches = [
                row
                for row in imap.fetch_rows(
                    client,
                    cfg,
                    folder,
                    selected[b"UIDVALIDITY"],
                    ids,
                    sent=folder == sent,
                    preview=16384,
                )
                if row["meta"]["messageID"] == m["messageID"] and not row["meta"]["isDraft"]
            ]
            if len(matches) > 1:
                raise MailError("Multiple copies of this message. Search the mailbox again.")
            if matches:
                return current(client, cfg, matches[0], full=True)
        raise imap.MissingMessage("This message is no longer in the mailbox.")


def current(client, cfg, ref, *, full=False, reading=False):
    uid = imap.check_origin(client, cfg, ref)
    m = ref["meta"]
    row = imap.fetch_rows(client, cfg, m["folder"], m["validity"], [uid], sent=m["outgoing"])[0]
    if row["id"] != ref["id"] or row["meta"]["messageID"] != m.get("messageID"):
        raise MailError("Message identity changed. Search again.")
    if m.get("isDraft"):
        row["meta"]["isDraft"] = True
    if full:
        raw = drafts.raw_message(client, uid)
        loaded = envelope(
            raw, uid, datetime.fromisoformat(row["date"]), body_limit=None, reading=reading
        )
        if loaded["meta"]["messageID"] != m.get("messageID"):
            raise MailError("The full message did not match its preview.")
        row["body"] = loaded["body"]
        row["meta"].update(loaded["meta"])
    return row


def export_part(home, client, cfg, ref, number):
    available = drafts.parts(drafts.original(client, cfg, ref))
    if number not in available:
        raise MailError("Open this message to list its MIME part numbers.")
    return export_native(home, available[number])


def export_native(home, part):
    result = tools_files.export(
        home, part.get_payload(decode=True), part.get_filename(), part.get_content_type()
    )
    try:
        preview = drafts.attachment(part)
        if text := preview.get("text"):
            result.update(
                text=text[:12000], truncated=bool(preview.get("truncated")) or len(text) > 12000
            )
    except Exception:  # noqa: BLE001 - parsing may fail independently of native export
        # Preserve access to native bytes even if OCR or extraction must be done separately.
        result["preview_error"] = "Could not extract text. Inspect the original file."
    return result


def change(home, db, ref, *, read=None, flagged=None, destination=None, sender_action=None):
    if ref["kind"] != "mail":
        raise MailError("Use a mail result id.")
    if read is None and flagged is None and not destination and not sender_action:
        raise MailError("Specify a mailbox change.")
    if sender_action == "block" and destination not in (None, "trash"):
        raise MailError("Blocking already moves the message to trash.")
    if (destination or sender_action == "block") and imap.pending_reply(db, ref):
        raise MailError("Save or dismiss the pending reply before moving this email.")
    cfg = imap.account(home, ref["meta"]["provider"])
    if read is None and (destination == "trash" or sender_action == "block"):
        read = True
    operations = []
    with imap.session(home, cfg) as client:
        if cfg.get("allow_changes") is not True:
            raise MailError("Mailbox changes are disabled for this account.")
        row = current(client, cfg, ref)
        if row["meta"]["isDraft"]:
            raise MailError("This message is an unsent draft.")
        if destination:
            listing = imap.folders(client)
            target = (
                imap.special(cfg, listing, destination)
                if destination in {"archive", "trash"}
                else destination
            )
            if target not in listing or target == row["meta"]["folder"]:
                raise MailError("Choose a different existing folder.")
        try:
            for value, on, off in ((read, "read", "unread"), (flagged, "flag", "unflag")):
                if value is not None:
                    action = on if value else off
                    imap.apply_action(client, cfg, row, action)
                    operations.append(action)
            if sender_action:
                subscriptions.apply(db, client, cfg, row, sender_action)
                operations.append(sender_action)
            if destination and sender_action != "block":
                imap.apply_action(client, cfg, row, "move", target)
                operations.append("move")
        except Exception as exc:
            if operations:
                raise MailError(
                    "Completed "
                    + ", ".join(operations)
                    + ". The next change failed. Recheck the mailbox before retrying."
                ) from exc
            raise
        finally:
            if operations and db.get(row["id"]):
                db.put([row])
        result = {
            k: row["meta"][k]
            for k in ("flagged", "seen", "movedTo", "blocked", "unsubscribeRequested")
            if k in row["meta"]
        }
        return {"completed": operations, **result}


def save(
    home,
    provider,
    body,
    *,
    reply=None,
    reply_all=False,
    to=None,
    cc=None,
    subject=None,
    sender=None,
    files=(),
    parts=(),
):
    cfg = imap.account(home, provider)
    if cfg.get("allow_changes") is not True:
        raise MailError("Mailbox changes are disabled for this account.")
    if not body.strip():
        raise MailError("Specify a draft body.")
    if reply:
        if reply["kind"] != "mail" or reply["meta"]["account"] != cfg["key"]:
            raise MailError("Use the original email's provider.")
        if to or cc or subject:
            raise MailError("For a reply, recipients and subject come from the original message.")
    elif not to or not subject or reply_all or parts:
        raise MailError("A new email needs To and Subject. Only replies can reuse original parts.")
    plain, html = alternatives(body.strip())
    with imap.session(home, cfg) as client:
        draft = {"id": "pending", "body": plain, "html": html}
        if reply:
            row = current(client, cfg, reply)
            if row["meta"]["isDraft"]:
                raise MailError("Reply to the original email, not an unsent draft.")
            letter = drafts.original(client, cfg, row)
            msg = drafts.compose(cfg, letter, draft, reply_all, parts, sender=sender)
        else:
            msg = drafts.new_message(cfg, draft, sender or cfg["address"], to, cc, subject)
        budget = 20 * 1024 * 1024
        for name in files:
            data = tools_files.load(home, name, budget)
            budget -= len(data)
            major, minor = (mimetypes.guess_type(name)[0] or "application/octet-stream").split(
                "/", 1
            )
            msg.add_attachment(data, maintype=major, subtype=minor, filename=Path(name).name)
        # A network retry of the same draft should locate the previous copy.
        digest = identifier(
            "bok-draft", cfg["key"], json.dumps(drafts.fingerprint(msg), default=str)
        )
        msg.replace_header("Message-ID", f"<{digest}@bok.invalid>")
        return drafts.save_verified(client, cfg, msg) | {
            "sent": False,
            "sender": str(msg["From"]),
            "to": str(msg["To"]),
            "cc": str(msg.get("Cc", "")),
            "subject": str(msg["Subject"]),
            "files": [part.get_filename() for part in msg.iter_attachments()],
        }
