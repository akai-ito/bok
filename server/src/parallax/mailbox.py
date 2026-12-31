"""Explicit IMAP sessions. No SMTP transport, automatic sign-in or discovery on import."""

import json
import os
import re
import ssl
import tempfile
import time
from contextlib import contextmanager
from datetime import UTC, datetime
from fcntl import LOCK_EX, flock

import httpx
from imapclient import IMAPClient
from imapclient.exceptions import IMAPClientError

from .mail import envelope, identifier

HOSTS = {
    "icloud": "imap.mail.me.com",
    "outlook": "outlook.office365.com",
    "gmail": "imap.gmail.com",
}
NAMES = {"icloud": "iCloud", "outlook": "Outlook", "gmail": "Gmail"}
TOKEN_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
SPECIAL = {"sent": b"\\Sent", "drafts": b"\\Drafts", "trash": b"\\Trash", "archive": b"\\Archive"}
PREVIEW = 262144


class MailError(Exception):
    """Safe to display. Never include source data or provider diagnostics."""


class MissingMessage(MailError):
    pass


class ThreadLimit(MailError):
    pass


def account(home, provider):
    if provider not in HOSTS:
        raise MailError("Unknown mail provider.")
    path = home / (provider + ".json")
    if not path.is_file() or path.stat().st_mode & 0o077:
        raise MailError("Set up the private account file with owner-only permissions.")
    cfg = json.loads(path.read_text())
    address = cfg.get("apple_id" if provider == "icloud" else "address")
    if not address or "@" not in address or any(c.isspace() for c in address):
        raise MailError("Check the account address.")
    return dict(
        cfg, address=address, provider=provider, key=identifier(provider, address.casefold())
    )


def configured(home):
    return [p for p in HOSTS if (home / (p + ".json")).is_file()]


def outlook_token(home, cfg):
    # Inbox, Sent and interactive searches share rotating credentials across processes.
    with (home / ".outlook.lock").open("a") as lock:
        flock(lock, LOCK_EX)
        path = home / "outlook.json"
        data = json.loads(path.read_text())
        if data["address"] != cfg["address"]:
            raise MailError("The mail account changed.")
        if data.get("access_token") and data.get("expires_at", 0) > time.time() + 180:
            return data["access_token"]
        resp = httpx.post(
            TOKEN_URL,
            data={
                "client_id": data["client_id"],
                "refresh_token": data["refresh_token"],
                "grant_type": "refresh_token",
                "scope": "https://outlook.office.com/IMAP.AccessAsUser.All offline_access",
            },
            timeout=25,
        )
        if resp.status_code != 200:
            raise MailError("Reconnect Outlook to renew IMAP access.")
        result = resp.json()
        data.update(
            access_token=result["access_token"],
            expires_at=time.time() + int(result["expires_in"]),
            refresh_token=result.get("refresh_token", data["refresh_token"]),
        )
        with tempfile.NamedTemporaryFile(mode="w", dir=home, delete=False) as out:
            json.dump(data, out)
            out.flush()
            os.fsync(out.fileno())
        os.replace(out.name, path)
        return data["access_token"]


@contextmanager
def session(home, cfg):
    provider = cfg["provider"]
    client = IMAPClient(
        HOSTS[provider], port=993, ssl=True, ssl_context=ssl.create_default_context(), timeout=30
    )
    client.normalise_times = False
    try:
        if provider == "outlook":
            client.oauth2_login(cfg["address"], outlook_token(home, cfg))
        else:
            client.login(cfg["address"], cfg["app_password"])
        yield client
    finally:
        # Closing a selected writable folder with CLOSE could expunge someone else's deletions.
        client.shutdown()


def folders(client):
    return {
        name: {f.lower() for f in flags}
        for flags, _, name in client.list_folders()
        if b"\\noselect" not in {f.lower() for f in flags}
    }


def special(cfg, listing, role):
    explicit = cfg.get("folders", {}).get(role)
    if explicit is not None:
        if explicit not in listing:
            raise MailError("Check the configured folder against the mailbox.")
        return explicit
    matches = [name for name, flags in listing.items() if SPECIAL[role].lower() in flags]
    if role == "archive" and cfg.get("provider") == "gmail" and not matches:
        matches = [name for name, flags in listing.items() if b"\\all" in flags]
    if len(matches) != 1:
        raise MailError("Configure the exact " + role + " folder for this account.")
    return matches[0]


def flags_of(flags):
    names = {f.lower() for f in flags}
    return {"seen": b"\\seen" in names, "flagged": b"\\flagged" in names}


def scoped_uid(cfg, folder, validity, uid):
    return identifier(cfg["key"], folder, validity, uid)


def fetch_rows(client, cfg, folder, validity, uids, *, sent=False, preview=PREVIEW):
    if not uids:
        return []
    results = client.fetch(
        uids, ["FLAGS", "RFC822.SIZE", "INTERNALDATE", f"BODY.PEEK[]<0.{preview}>"]
    )
    rows = []
    for uid in uids:
        if uid not in results:
            raise MissingMessage("A message changed during retrieval. Refresh the mailbox.")
        fields = results[uid]
        raw = fields[b"BODY[]<0>"]
        # Outlook's estimated size can be wildly different from its MIME literal.
        # A short partial is the end of the message. At the boundary, require
        # another bounded download before treating the preview as complete.
        complete = (
            len(raw) < preview
            if cfg["provider"] == "outlook"
            else len(raw) == fields[b"RFC822.SIZE"]
        )
        row = envelope(
            raw,
            scoped_uid(cfg, folder, validity, uid),
            fields.get(b"INTERNALDATE") or datetime.now(UTC),
            complete=complete,
        )
        row["source"] = NAMES[cfg["provider"]] + (
            " Sent" if sent else " Inbox" if folder.upper() == "INBOX" else " Mail"
        )
        row["meta"].update(
            provider=cfg["provider"],
            account=cfg["key"],
            folder=folder,
            validity=int(validity),
            mailUID=uid,
            received=fields[b"INTERNALDATE"].astimezone(UTC).isoformat()
            if fields.get(b"INTERNALDATE")
            else None,
            outgoing=sent,
            isDraft=folder == cfg.get("folders", {}).get("drafts")
            or b"\\draft" in {x.lower() for x in fields[b"FLAGS"]},
            **flags_of(fields[b"FLAGS"]),
        )
        rows.append(row)
    return rows


def import_folder(db, client, cfg, folder, sent):
    """Bound the first load only. Catch up all later arrivals, including after downtime."""
    selected = client.select_folder(folder, readonly=True)
    validity = selected[b"UIDVALIDITY"]
    cursor = "mail.cursor." + identifier(cfg["key"], folder)
    with db.db() as conn:
        saved = conn.execute("SELECT value FROM preferences WHERE key=?", (cursor,)).fetchone()
    last = 0
    if saved:
        previous, last = json.loads(saved[0])
        if previous != validity:
            raise MailError("Folder identity changed. Reconcile the account before resuming.")
        # A reversed n:* sequence can return the last UID even when nothing is new.
        ids = sorted(i for i in client.search(["UID", f"{last + 1}:*"]) if i > last)
    else:
        count = selected[b"EXISTS"]
        ids = sorted(client.search([f"{max(1, count - 59)}:{count}"])) if count else []
    # Finish the first snapshot and its watermark in a single transaction.
    initial = []
    for offset in range(0, max(1, len(ids)), 20):
        batch = ids[offset : offset + 20]
        rows = fetch_rows(client, cfg, folder, validity, batch, sent=sent)
        rows = [r for r in rows if not r["meta"].get("isDraft")]
        if batch:
            last = batch[-1]
        if saved is None:
            initial.extend(rows)
            if offset + 20 < len(ids):
                continue
            rows = initial
        db.put(
            rows,
            mail_cursor=(cursor, json.dumps([validity, last])),
            incoming=not sent and saved is not None,
            live=saved is not None,
        )
    db.status(NAMES[cfg["provider"]] + (" Sent" if sent else " Inbox"), len(ids), "Synced")
    return len(ids)


def monitor(home, db, provider, sent, once=False):
    cfg = account(home, provider)
    with session(home, cfg) as client:
        folder = special(cfg, folders(client), "sent") if sent else "INBOX"
        if not once and not client.has_capability("IDLE"):
            raise MailError("This account does not advertise IMAP IDLE.")
        while True:
            import_folder(db, client, cfg, folder, sent)
            if once:
                return
            try:
                client.idle()
                try:
                    client.idle_check(timeout=240)
                finally:
                    client.idle_done()
            except IMAPClientError as exc:
                # Idle sessions may be closed by the provider. Re-select and
                # catch up by UID, without retrying sign-in or folder errors.
                raise ConnectionError("IMAP IDLE interrupted.") from exc


def watch_folder(home, db, provider, sent):
    from imapclient.exceptions import IMAPClientAbortError

    name = NAMES[provider] + (" Sent" if sent else " Inbox")
    delay = 1
    while True:
        try:
            monitor(home, db, provider, sent)
        except (
            ConnectionError,
            TimeoutError,
            ssl.SSLEOFError,
            IMAPClientAbortError,
            MissingMessage,
        ) as exc:
            db.stopped(name, type(exc).__name__ + " · reconnecting")
            time.sleep(delay)
            delay = min(60, delay * 2)
        except Exception as exc:
            db.stopped(name, str(exc) if isinstance(exc, MailError) else type(exc).__name__)
            raise


def check_origin(client, cfg, item, *, write=False):
    meta = item["meta"]
    if cfg["key"] != meta["account"]:
        raise MailError("The original mail account is no longer connected.")
    if write and cfg.get("allow_changes") is not True:
        raise MailError("Mailbox changes are disabled for this account.")
    selected = client.select_folder(meta["folder"], readonly=not write)
    if selected[b"UIDVALIDITY"] != meta["validity"]:
        raise MailError("The folder was replaced. Search again.")
    uid = meta["mailUID"]
    if uid not in client.fetch([uid], ["FLAGS"]):
        raise MissingMessage("This message is no longer in that folder.")
    return uid


def matches(client, cfg, folder, criteria, limit, anchor=None):
    listing = folders(client)
    if folder is None:
        folder = special(cfg, listing, "drafts")
    if folder not in listing:
        raise MailError("Select a mailbox folder.")
    selected = client.select_folder(folder, readonly=True)
    if anchor:
        meta = anchor["meta"]
        if (
            meta["account"] != cfg["key"]
            or meta["folder"] != folder
            or meta["validity"] != selected[b"UIDVALIDITY"]
        ):
            raise MailError("Mailbox changed. Start the search again.")
    ids = client.search(criteria, charset="UTF-8" if not str(criteria).isascii() else None)
    if anchor:
        ids = [uid for uid in ids if uid < meta["mailUID"]]
    ids = sorted(ids, reverse=True)
    sent = folder == special(cfg, listing, "sent")
    rows = fetch_rows(client, cfg, folder, selected[b"UIDVALIDITY"], ids[:limit], sent=sent)
    if folder == cfg.get("folders", {}).get("drafts") or b"\\drafts" in listing[folder]:
        # Not all clients mark a draft with the per-message flag.
        for row in rows:
            row["meta"]["isDraft"] = True
    return rows


def conversation(client, cfg, item, *, for_model=False):
    """Follow the actual References graph, excluding subject-only and substring matches."""
    check_origin(client, cfg, item)
    listing = folders(client)
    sent = special(cfg, listing, "sent")
    if for_model:
        drafts = special(cfg, listing, "drafts")
        listing = [name for name in listing if name != drafts and b"\\drafts" not in listing[name]]
    messages = {}
    pending = set(item["meta"]["references"])
    if mid := item["meta"].get("messageID"):
        pending.add(mid)
    checked = set()
    while pending:
        if len(checked) + len(pending) > 100:
            raise ThreadLimit("This thread exceeds the 100-message review limit.")
        batch = sorted(pending)[:8]
        pending.difference_update(batch)
        checked.update(batch)
        criteria = []
        for mid in batch:
            for header in ("Message-ID", "References", "In-Reply-To"):
                if criteria:
                    criteria = ["OR", criteria]
                criteria.append(["HEADER", header, "<" + mid + ">"])
        for folder in listing:
            selected = client.select_folder(folder, readonly=True)
            ids = client.search(criteria)
            if len(ids) > 100:
                raise ThreadLimit("This thread exceeds the 100-message review limit.")
            rows = fetch_rows(
                client, cfg, folder, selected[b"UIDVALIDITY"], ids, sent=folder == sent
            )
            for row in rows:
                meta = row["meta"]
                mid = meta.get("messageID")
                if not mid or (for_model and meta.get("isDraft")):
                    continue
                links = set(meta["references"] + [mid])
                if links.intersection(batch):
                    if mid not in messages or meta["outgoing"]:
                        messages[mid] = row
                    pending.update(links - checked)
    if item["meta"]["messageID"] not in messages:
        raise MailError("The server could not locate the exact thread.")
    return sorted(messages.values(), key=lambda row: row["date"])


def pending_reply(db, row):
    with db.db() as conn:
        return (
            conn.execute(
                "SELECT 1 FROM records WHERE kind='draft' AND json_extract(meta,'$.origin')=?",
                (row["id"],),
            ).fetchone()
            is not None
        )


def apply_action(client, cfg, item, action, destination=None):
    uid = check_origin(client, cfg, item, write=True)
    meta = item["meta"]
    if action in {"read", "unread", "flag", "unflag"}:
        on = action in {"read", "flag"}
        field, flag = (
            ("seen", b"\\Seen") if action in {"read", "unread"} else ("flagged", b"\\Flagged")
        )
        change = client.add_flags if on else client.remove_flags
        change([uid], [flag])
        flags = flags_of(client.fetch([uid], ["FLAGS"])[uid][b"FLAGS"])
        if flags[field] != on:
            raise MailError("The server did not confirm the flag change.")
        meta.update(flags)
        return item
    listing = folders(client)
    if action in {"archive", "trash"}:
        destination = special(cfg, listing, action)
    if (
        action not in {"move", "archive", "trash"}
        or destination not in listing
        or destination == meta["folder"]
    ):
        raise MailError("Choose a different existing folder.")
    if client.has_capability("MOVE"):
        client.move([uid], destination)
    elif client.has_capability("UIDPLUS"):
        # A provider without MOVE must prove the exact copy before retiring the source UID.
        # imaplib stores the tagged success code separately from IMAPClient.copy's result.
        client._imap.response("COPYUID")
        client.copy([uid], destination)
        _, codes = client._imap.response("COPYUID")
        proof = (
            re.fullmatch(rb"(\d+) (\d+) (\d+)", codes[0] or b"")
            if codes and len(codes) == 1
            else None
        )
        if not proof or int(proof[2]) != uid:
            raise MailError("Copy unverified. Check both folders before retrying.")
        dest = client.select_folder(destination, readonly=True)
        copy_uid = int(proof[3])
        if dest[b"UIDVALIDITY"] != int(proof[1]) or copy_uid not in client.fetch(
            [copy_uid], ["FLAGS"]
        ):
            raise MailError("Copy not found. Check both folders before retrying.")
        check_origin(client, cfg, item, write=True)
        client.delete_messages([uid])
        client.uid_expunge([uid])
    else:
        raise MailError("The mailbox needs MOVE or UIDPLUS.")
    if uid in client.fetch([uid], ["FLAGS"]):
        raise MailError("Move not verified. Check both folders before retrying.")
    meta.update(movedTo=destination)
    return item
