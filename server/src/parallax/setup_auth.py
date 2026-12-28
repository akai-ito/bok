"""Owner-initiated sign-ins. Only publish verified sessions, never challenge credentials."""

import asyncio
import base64
import io
import json
import os
import sqlite3
import tempfile
import time
from contextlib import closing
from pathlib import Path

import httpx
import segno

from . import mail, mailbox
from .mail import CAL, DAV

CARD = "{urn:ietf:params:xml:ns:carddav}"
SESSIONS = {"telegram": "telegram.session", "whatsapp": "whatsapp.db"}
HISTORY = ".whatsapp-history"
HISTORY_WINDOW = 4


def save(path, data):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as out:
        try:
            json.dump(data, out, ensure_ascii=False)
            out.flush()
            os.fsync(out.fileno())
            os.replace(out.name, path)
        finally:
            Path(out.name).unlink(missing_ok=True)


def collections(client, kind):
    if kind == "calendar":
        principal = mail.find(client, mail.BASE, "current-user-principal")
        base = mail.find(client, principal, "c:calendar-home-set")
        resource = CAL + kind
    else:
        principal = mail.find(client, "https://contacts.icloud.com/", "current-user-principal")
        target, root = mail.dav(
            client,
            "PROPFIND",
            principal,
            '<propfind xmlns="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">'
            "<prop><c:addressbook-home-set/></prop></propfind>",
            0,
        )
        base = mail.url(target, root.findtext(f".//{CARD}addressbook-home-set/{DAV}href"))
        resource = CARD + kind
    target, root = mail.dav(
        client,
        "PROPFIND",
        base,
        '<propfind xmlns="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">'
        "<prop><resourcetype/><displayname/><current-user-privilege-set/>"
        "<c:supported-calendar-component-set/></prop></propfind>",
        1,
    )
    choices = []
    for res in root.findall(DAV + "response"):
        if res.find(f".//{DAV}resourcetype/{resource}") is None:
            continue
        components = res.findall(f".//{CAL}supported-calendar-component-set/{CAL}comp")
        if components and not any(c.get("name") == "VEVENT" for c in components):
            continue
        rights = {
            r.tag for r in res.findall(f".//{DAV}current-user-privilege-set/{DAV}privilege/*")
        }
        writable = bool(rights.intersection({DAV + "all", DAV + "write", DAV + "write-content"}))
        if not (writable or (kind == "calendar" and DAV + "read" in rights)):
            continue
        address = mail.url(target, res.findtext(DAV + "href")).rstrip("/") + "/"
        name = res.findtext(".//" + DAV + "displayname") or kind.capitalize()
        choices.append(
            {"id": mail.identifier(address), "name": name, "url": address, "writable": writable}
        )
    return choices


def verify_mail(home, provider, cfg):
    # Isolate Outlook token rotation from the active account while verifying IMAP.
    with tempfile.TemporaryDirectory(dir=home) as directory:
        tmp = Path(directory)
        path = tmp / f"{provider}.json"
        save(path, cfg)
        account = mailbox.account(tmp, provider)
        with mailbox.session(tmp, account) as client:
            listing = mailbox.folders(client)
            client.select_folder("INBOX", readonly=True)
        cfg = json.loads(path.read_text())
    names = {
        "sent": ("sent", "sent messages", "sent items"),
        "drafts": ("drafts",),
        "trash": ("trash", "deleted messages", "deleted items", "bin"),
        "archive": ("archive",),
    }
    roles = {}
    for role in mailbox.SPECIAL:
        try:
            roles[role] = mailbox.special(account, listing, role)
        except mailbox.MailError:
            matches = [k for k in listing if k.casefold() in names[role]]
            if len(matches) == 1:
                roles[role] = matches[0]
    cfg.update(available_folders=list(listing), folders=roles, allow_changes=False)
    if provider == "icloud":
        with httpx.Client(auth=(cfg["apple_id"], cfg["app_password"]), timeout=35) as client:
            cfg["calendars"] = collections(client, "calendar")
            cfg["addressbooks"] = collections(client, "addressbook")
    return cfg


async def outlook(client_id, progress):
    async with httpx.AsyncClient(timeout=25) as client:
        start = await client.post(
            mailbox.TOKEN_URL.rsplit("/", 1)[0] + "/devicecode",
            data={
                "client_id": client_id,
                "scope": "https://outlook.office.com/IMAP.AccessAsUser.All offline_access",
            },
        )
        challenge = start.raise_for_status().json()
        progress("link", code=challenge["user_code"], link=challenge["verification_uri"])
        interval = max(1, int(challenge.get("interval", 5)))
        expires = time.monotonic() + int(challenge["expires_in"])
        while time.monotonic() + interval < expires:
            await asyncio.sleep(interval)
            result = await client.post(
                mailbox.TOKEN_URL,
                data={
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "client_id": client_id,
                    "device_code": challenge["device_code"],
                },
            )
            data = result.json()
            if data.get("error") == "authorization_pending":
                continue
            if data.get("error") == "slow_down":
                interval += 5
                continue
            result.raise_for_status()
            progress("connecting")
            return {
                "client_id": client_id,
                "refresh_token": data["refresh_token"],
                "access_token": data["access_token"],
                "expires_at": time.time() + int(data["expires_in"]),
            }
        raise TimeoutError


async def telegram(tmp, phone, app, progress, replies):
    from telethon import errors

    from . import pair

    client = pair.telegram(tmp, (int(app["api_id"]), app["api_hash"]))
    try:
        await client.connect()
        challenge = await client.send_code_request(phone)
        progress("code")
        try:
            await client.sign_in(
                phone=phone, code=await replies.get(), phone_code_hash=challenge.phone_code_hash
            )
        except errors.SessionPasswordNeededError:
            progress("password")
            await client.sign_in(password=await replies.get())
        if not await client.is_user_authorized():
            raise PermissionError
    finally:
        await client.disconnect()


async def whatsapp(tmp, phone, progress):
    from neonize.aioze.client import NewAClient
    from neonize.aioze.events import ConnectedEv, HistorySyncEv, LoggedOutEv, MessageEv

    from . import sources

    client = NewAClient(str(tmp / SESSIONS["whatsapp"]))
    done = asyncio.get_running_loop().create_future()
    pairing = False
    lost = asyncio.Event()

    @client.event.qr
    async def code(_, data):
        nonlocal pairing
        if pairing or done.done():
            return
        try:
            if phone:
                pairing = True
                value = await client.PairPhone(phone.lstrip("+"), True)
                if not done.done():
                    progress("link", code=value)
            else:
                buf = io.BytesIO()
                segno.make_qr(data, error="m").save(buf, kind="png", scale=8, border=4)
                progress("link", qr=base64.b64encode(buf.getvalue()).decode())
        except Exception as exc:  # noqa: BLE001 - propagate callback failures to the login task
            if not done.done():
                done.set_exception(exc)

    @client.event(ConnectedEv)
    async def connected(*_):
        if not done.done():
            progress("connecting")
            done.set_result(True)

    @client.event(LoggedOutEv)
    async def logout(*_):
        lost.set()
        if not done.done():
            done.set_exception(PermissionError())

    # WhatsApp can deliver history during pairing. Do not lose it or submit it as live.
    def buffer(rows):
        with (tmp / HISTORY).open("a") as out:
            for row in rows:
                if row:
                    out.write(json.dumps(row) + "\n")

    @client.event(HistorySyncEv)
    async def history(_, event):
        buffer(sources.history_messages(event))

    @client.event(MessageEv)
    async def incoming(_, event):
        buffer([sources.live_message(event)])

    task = await client.connect()
    try:
        await asyncio.wait([task, done], timeout=180, return_when=asyncio.FIRST_COMPLETED)
        if task.done():
            task.result()
            raise ConnectionError
        if not done.done():
            raise TimeoutError
        done.result()
        # Give the initial history transfer a brief window before yielding to the watcher.
        disconnected = asyncio.create_task(lost.wait())
        try:
            stopped, _ = await asyncio.wait(
                [task, disconnected], timeout=HISTORY_WINDOW, return_when=asyncio.FIRST_COMPLETED
            )
            if stopped:
                raise ConnectionError
        finally:
            disconnected.cancel()
            await asyncio.gather(disconnected, return_exceptions=True)
    finally:
        done.cancel()
        try:
            await client.disconnect()
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)


def install_session(tmp, home, provider):
    # Snapshot SQLite after disconnect, including any uncheckpointed WAL pages.
    path = tmp / SESSIONS[provider]
    target = tmp / "verified"
    with (
        closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db,
        closing(sqlite3.connect(target)) as out,
    ):
        db.backup(out)
    target.chmod(0o600)
    if provider == "whatsapp" and (tmp / HISTORY).exists():
        (tmp / HISTORY).chmod(0o600)
        os.replace(tmp / HISTORY, home / HISTORY)
    os.replace(target, home / path.name)


def load_history(home, db):
    path = home / HISTORY
    if path.exists():
        from . import setup, sources

        cutoff = sources.history_cutoff(setup.load(home)["history"]).isoformat()
        with path.open() as stream:
            rows = []
            for line in stream:
                row = json.loads(line)
                if row["date"] < cutoff:
                    continue
                rows.append(row)
                if len(rows) == 500:
                    db.put(rows, insert_only=True)
                    rows = []
            if rows:
                db.put(rows, insert_only=True)
        path.unlink()
