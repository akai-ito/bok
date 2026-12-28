"""First run and account settings. Mounted behind the single-owner API middleware."""

import asyncio
import json
import os
import re
import tempfile
from contextlib import contextmanager
from fcntl import LOCK_EX, flock
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import HTTPException, Request

from . import mailbox
from . import setup_auth as auth
from . import setup_workers as workers

DEFAULTS = {
    "complete": False,
    "background": False,
    "chat_full": False,
    "background_full": False,
    "mail_model": "codex",
    "messaging_model": "studio",
    "chat_model": "codex",
    "mail_shadow": False,
    "messaging_shadow": True,
    "history": "all",
    "timezone": "UTC",
    "calendar": None,
    "assistant_calendar": None,
    "addressbook": None,
    "auto_calendar": False,
    "auto_external": False,
    "auto_contacts": False,
}
PROVIDERS = ("icloud", "gmail", "outlook", "whatsapp", "telegram")
COLLECTIONS = {
    "calendar": "calendars",
    "assistant_calendar": "calendars",
    "addressbook": "addressbooks",
}
EMAIL = re.compile(r'[^\s@<>,;:"\x00-\x1f]+@[^\s@<>,;:"\x00-\x1f]+\.[^\s@<>,;:"\x00-\x1f]+')
HOST = re.compile(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}")


def read(path):
    if path.stat().st_mode & 0o077:
        raise PermissionError("Private setup files must be owner-only.")
    return json.loads(path.read_text())


def load(home):
    path = home / "setup.json"
    return DEFAULTS | (read(path) if path.exists() else {})


def config(home, provider):
    if provider in auth.SESSIONS:
        return {} if (home / auth.SESSIONS[provider]).is_file() else None
    path = home / f"{provider}.json"
    return read(path) if path.exists() else None


def available(cfg):
    return cfg is not None and set(cfg.get("folders", {})) == set(mailbox.SPECIAL)


def ready(home):
    return [
        p
        for p in PROVIDERS
        if (available(config(home, p)) if p in mailbox.HOSTS else config(home, p) is not None)
    ]


def check(test, message, code=422):
    if not test:
        raise HTTPException(code, message)


async def body(request):
    try:
        raw = await request.body()
        check(len(raw) <= 65536, "Settings request too large.", 413)
        value = json.loads(raw)
    except ValueError:
        raise HTTPException(400, "Expected JSON.") from None
    check(isinstance(value, dict), "Expected settings.")
    return value


def destinations(cloud, collection):
    return [item for item in cloud.get(collection, []) if item["writable"]]


def settings(home, old, changes):
    for key, value in changes.items():
        check(key in DEFAULTS and key != "complete", "Unknown setting.")
        if type(DEFAULTS[key]) is bool:
            check(type(value) is bool, "Expected a switch.")
        elif key.endswith("_model"):
            check(value in ("codex", "studio"), "Choose Codex or Studio.")
        elif key == "history":
            check(value in ("all", "365", "90", "none"), "Choose a history range.")
        elif key == "timezone":
            try:
                ZoneInfo(value)
            except (ZoneInfoNotFoundError, TypeError, ValueError):
                raise HTTPException(422, "Choose a valid time zone.") from None
    state = old | changes
    cloud = config(home, "icloud") or {}
    for key, collection in COLLECTIONS.items():
        if state[key] is not None:
            check(
                any(state[key] == item["id"] for item in destinations(cloud, collection)),
                "Choose an available iCloud collection.",
            )
    check(
        not state["calendar"] or state["calendar"] != state["assistant_calendar"],
        "Choose different calendars for you and the assistant.",
    )
    if state["calendar"] != old["calendar"] and "auto_calendar" not in changes:
        state["auto_calendar"] = False
    if state["addressbook"] != old["addressbook"] and "auto_contacts" not in changes:
        state["auto_contacts"] = False
    if not state["auto_calendar"] and "auto_external" not in changes:
        state["auto_external"] = False
    check(not state["auto_calendar"] or state["calendar"], "Choose your calendar first.")
    check(not state["auto_external"] or state["auto_calendar"], "Enable calendar changes first.")
    check(not state["auto_contacts"] or state["addressbook"], "Choose your address book first.")
    return state


def save_settings(home, state):
    if state["complete"] != load(home)["complete"]:
        for provider in mailbox.configured(home):
            with token_lock(home, provider):
                cfg = config(home, provider)
                grant_mail(cfg, state["complete"])
                auth.save(home / f"{provider}.json", cfg)
    cloud = config(home, "icloud")
    if cloud:
        for key, collection in COLLECTIONS.items():
            cloud.pop(key + "_url", None)
            for item in destinations(cloud, collection):
                if state[key] == item["id"]:
                    cloud[key + "_url"] = item["url"]
        cloud["timezone"] = state["timezone"]
        for key in ("auto_calendar", "auto_contacts", "auto_external"):
            cloud[key] = state["complete"] and state[key]
        for key in ("auto_create_contacts", "auto_corrections", "auto_photos"):
            cloud[key] = cloud["auto_contacts"]
        auth.save(home / "icloud.json", cloud)
    auth.save(home / "setup.json", state)


@contextmanager
def token_lock(home, provider):
    if provider != "outlook":
        yield
        return
    with (home / ".outlook.lock").open("a") as lock:
        flock(lock, LOCK_EX)
        yield


def grant_mail(cfg, active):
    allow = active and cfg.get("requested_changes", False)
    cfg.update(allow_changes=allow, auto_triage=allow, auto_lists=allow)


def account_options(home, provider, changes):
    check(provider in mailbox.HOSTS, "Choose a mail account.", 404)
    check(
        changes.keys() <= {"roles", "aliases", "signature", "unsubscribe_hosts", "allow_changes"},
        "Unknown mail setting.",
    )
    with token_lock(home, provider):
        cfg = config(home, provider)
        check(cfg is not None, "Connect this account first.", 409)
        before = cfg.get("folders", {})
        roles = changes.get("roles", before)
        check(
            isinstance(roles, dict)
            and roles.keys() <= mailbox.SPECIAL.keys()
            and all(
                name in cfg.get("available_folders", []) and name.upper() != "INBOX"
                for name in roles.values()
            )
            and len(roles) == len(set(roles.values())),
            "Choose different folders from this mailbox.",
        )
        if set(before) == set(mailbox.SPECIAL):
            check(set(roles) == set(mailbox.SPECIAL), "Choose all four folders.")
        cfg["folders"] = roles
        allow = changes.get("allow_changes", cfg.get("requested_changes", False))
        check(type(allow) is bool, "Expected a switch.")
        cfg["requested_changes"] = allow
        grant_mail(cfg, load(home)["complete"])
        for key, pattern in [("aliases", EMAIL), ("unsubscribe_hosts", HOST)]:
            if key in changes:
                values = changes[key]
                check(
                    isinstance(values, list)
                    and all(
                        isinstance(v, str) and len(v) <= 254 and pattern.fullmatch(v.lower())
                        for v in values
                    ),
                    "Check each address or host.",
                )
                cfg[key] = list(dict.fromkeys(v.lower() for v in values))
        address = cfg.get("apple_id") or cfg["address"]
        signature = changes.get("signature", cfg.get("signatures", {}).get(address, ""))
        check(isinstance(signature, str) and len(signature) <= 8000, "Use a shorter signature.")
        cfg["signatures"] = dict.fromkeys([address, *cfg.get("aliases", [])], signature)
        auth.save(home / f"{provider}.json", cfg)
        return before.get("sent") != roles.get("sent")


def validate(provider, values, home):
    check(provider in PROVIDERS, "Unknown provider.", 404)
    if provider in mailbox.HOSTS:
        address = values.get("address")
        check(
            isinstance(address, str) and len(address) <= 254 and EMAIL.fullmatch(address),
            "Enter the mailbox address.",
        )
        if provider == "outlook":
            check(
                os.environ.get("PARALLAX_OUTLOOK_CLIENT_ID"),
                "Microsoft sign-in needs an application ID on this server.",
                409,
            )
        else:
            password = values.get("password")
            check(
                isinstance(password, str) and 0 < len(password.strip()) <= 256,
                "Enter an app-specific password.",
            )
        return
    phone = values.get("phone", "")
    check(isinstance(phone, str), "Enter a phone number.")
    phone = re.sub(r"[ ()-]", "", phone)
    check(
        (not phone and provider == "whatsapp") or re.fullmatch(r"\+?[1-9][0-9]{6,14}", phone),
        "Include the country code in your phone number.",
    )
    values["phone"] = "+" + phone.lstrip("+") if phone else ""
    if provider == "telegram" and not (home / "telegram.json").exists():
        check(
            re.fullmatch("[1-9][0-9]{3,9}", str(values.get("api_id")))
            and re.fullmatch("[a-fA-F0-9]{32}", str(values.get("api_hash"))),
            "Enter the Telegram application ID and hash.",
        )


class Login:
    def __init__(self):
        self.replies = asyncio.Queue(maxsize=1)
        self.progress("connecting")

    def progress(self, stage, **fields):
        self.public = dict(stage=stage, **fields)

    async def verify(self, home, provider, values, tmp):
        if provider == "telegram":
            path = home / "telegram.json"
            app = (
                read(path)
                if path.is_file()
                else {"api_id": int(values["api_id"]), "api_hash": values["api_hash"]}
            )
            await auth.telegram(tmp, values["phone"], app, self.progress, self.replies)
            return app
        if provider == "whatsapp":
            await auth.whatsapp(tmp, values["phone"], self.progress)
            return
        if provider == "outlook":
            cfg = await auth.outlook(os.environ["PARALLAX_OUTLOOK_CLIENT_ID"], self.progress)
        else:
            cfg = {"app_password": values["password"].strip().replace(" ", "")}
        cfg["apple_id" if provider == "icloud" else "address"] = values["address"]
        return await asyncio.to_thread(auth.verify_mail, home, provider, cfg)


def snapshot(home, db, logins):
    state = load(home)
    with db.db() as conn:
        errors = dict(conn.execute("SELECT source,status FROM sync WHERE status LIKE 'Stopped%'"))
    state["telegram_registered"] = (home / "telegram.json").is_file()
    cloud = config(home, "icloud") or {}
    for kind in ("calendars", "addressbooks"):
        state[kind] = [{"id": c["id"], "name": c["name"]} for c in destinations(cloud, kind)]
    accounts = []
    for p in PROVIDERS:
        cfg = config(home, p)
        row = {
            "id": p,
            "connected": cfg is not None,
            "stage": "idle",
            "folders": [],
            "roles": {},
            "aliases": [],
            "signature": "",
            "unsubscribe_hosts": [],
            "allow_changes": False,
        }
        if cfg is not None:
            row.update(
                stage="connected",
                account=cfg.get("apple_id") or cfg.get("address"),
                folders=cfg.get("available_folders", []),
                roles=cfg.get("folders", {}),
                allow_changes=cfg.get("requested_changes", False),
                aliases=cfg.get("aliases", []),
                unsubscribe_hosts=cfg.get("unsubscribe_hosts", []),
            )
            row["signature"] = cfg.get("signatures", {}).get(row["account"], "")
            if p in mailbox.HOSTS and not available(cfg):
                row["detail"] = "Choose Sent, Drafts, Trash and Archive before syncing."
            elif state["complete"]:
                row["detail"] = (
                    " · ".join(
                        f"{source} {errors[source]}"
                        for source in workers.sources(p)
                        if source in errors
                    )
                    or None
                )
        elif p in logins:
            row.update(logins[p].public)
        accounts.append(row)
    return dict(state, connections=accounts)


def install(app, home, db):
    logins = {}
    lock = asyncio.Lock()

    async def reconcile(previous, state, before, *, sent_changed=None):
        # Save grants before launching workers so they read the owner's current choices.
        old = workers.desired(previous, before)
        new = workers.desired(state, ready(home))
        retry = bool(previous.get("worker_error"))
        state.pop("worker_error", None)
        await asyncio.to_thread(save_settings, home, state)
        if not state["complete"]:
            return
        from .store import stamp

        with db.db() as c:
            c.executemany(
                "INSERT OR IGNORE INTO preferences VALUES(?,?)",
                [("history.start." + p, stamp()) for p in ready(home)],
            )
        workers.queue_changes(db, state["background"])
        try:
            changed = []
            if sent_changed:
                changed.append(f"parallax-source@{sent_changed}-sent.service")
            if previous["history"] != state["history"]:
                changed.append("parallax-source@telegram.service")
            for unit in changed:
                if unit in old and unit in new:
                    await asyncio.to_thread(workers.manage, False, [unit])
                    old.remove(unit)
            await asyncio.to_thread(workers.apply, home, db, old, new, retry)
        except (workers.ServiceError, OSError) as error:
            message = (
                str(error)
                if isinstance(error, workers.ServiceError)
                else "Could not start syncing."
            )
            if not previous["complete"]:
                workers.queue_changes(db, False)
                state["complete"] = False
                try:
                    await asyncio.to_thread(workers.manage, False, new)
                except workers.ServiceError:
                    message = (
                        "Could not activate Bok or confirm the services stopped. Check the server."
                    )
            state["worker_error"] = message
            await asyncio.to_thread(save_settings, home, state)
            raise HTTPException(409, message) from None

    async def signin(provider, login, values):
        try:
            with tempfile.TemporaryDirectory(dir=home) as directory:
                tmp = Path(directory)
                async with asyncio.timeout(960 if provider == "outlook" else 300):
                    cfg = await login.verify(home, provider, values, tmp)
                async with lock:
                    if logins.get(provider) is not login:
                        return
                    previous = load(home)
                    before = ready(home)
                    if provider in auth.SESSIONS:
                        if provider == "telegram":
                            auth.save(home / "telegram.json", cfg)
                        await asyncio.to_thread(auth.install_session, tmp, home, provider)
                    else:
                        auth.save(home / f"{provider}.json", cfg)
                    del logins[provider]
                    await reconcile(previous, previous.copy(), before)
        except TimeoutError:
            login.progress("error", detail="Sign-in timed out. Start again.")
        except Exception:  # noqa: BLE001 - keep credentials out of logs and error responses
            # Protocol exceptions can contain addresses, passwords or session material.
            login.progress(
                "error",
                detail={
                    "icloud": "Check the iCloud Mail address and app-specific password, Calendar and Contacts access.",
                    "gmail": "Check the Gmail address and app password.",
                    "outlook": "Check Microsoft consent, the Outlook address and IMAP access.",
                    "whatsapp": "Could not link WhatsApp. Check Linked Devices and try again.",
                    "telegram": "Check the Telegram number and sign-in details, then try again.",
                }[provider],
            )

    @app.get("/v1/setup")
    async def get_setup():
        async with lock:
            return snapshot(home, db, logins)

    @app.put("/v1/setup")
    async def update_setup(request: Request):
        updates = await body(request)
        async with lock:
            old = load(home)
            await reconcile(old, settings(home, old, updates), ready(home))
            return snapshot(home, db, logins)

    @app.post("/v1/setup/finish")
    async def finish():
        async with lock:
            check(
                all(login.task.done() for login in logins.values()),
                "Finish or cancel sign-in first.",
                409,
            )
            before = ready(home)
            for provider in mailbox.configured(home):
                check(
                    provider in before,
                    f"Choose the four folders for {mailbox.NAMES[provider]} first.",
                    409,
                )
            old = load(home)
            await reconcile(old, settings(home, old, {}) | {"complete": True}, before)
            return snapshot(home, db, logins)

    @app.post("/v1/setup/{provider}/connect")
    async def connect(provider: str, request: Request):
        values = await body(request)
        async with lock:
            validate(provider, values, home)
            check(config(home, provider) is None, "Disconnect the current account first.", 409)
            check(
                provider not in logins or logins[provider].task.done(),
                "Sign-in is in progress.",
                409,
            )
            login = logins[provider] = Login()
            login.task = asyncio.create_task(signin(provider, login, values))
            return snapshot(home, db, logins)

    @app.post("/v1/setup/{provider}/confirm")
    async def confirm(provider: str, request: Request):
        values = await body(request)
        async with lock:
            login = logins.get(provider)
            check(provider == "telegram" and login, "No pending sign-in.", 409)
            stage = login.public["stage"]
            check(stage in {"code", "password"}, "No pending verification.", 409)
            value = values.get(stage)
            check(isinstance(value, str) and 0 < len(value) <= 512, "Enter the requested value.")
            login.progress("connecting")
            login.replies.put_nowait(value)
            return snapshot(home, db, logins)

    @app.put("/v1/setup/{provider}")
    async def update_account(provider: str, request: Request):
        changes = await body(request)
        async with lock:
            previous = load(home)
            before = ready(home)
            changed = await asyncio.to_thread(account_options, home, provider, changes)
            await reconcile(
                previous, previous.copy(), before, sent_changed=provider if changed else None
            )
            return snapshot(home, db, logins)

    @app.delete("/v1/setup/{provider}")
    async def disconnect(provider: str, cancel_only: bool = False):
        check(provider in PROVIDERS, "Unknown provider.", 404)
        async with lock:
            if cancel_only and provider not in logins:
                return snapshot(home, db, logins)
            login = logins.pop(provider, None)
            if login:
                login.task.cancel()
                await asyncio.gather(login.task, return_exceptions=True)
            if config(home, provider) is None:
                return snapshot(home, db, logins)
            old = load(home)
            before = ready(home)
            after = [p for p in before if p != provider]
            state = old.copy()
            if provider == "icloud":
                state.update(
                    calendar=None,
                    assistant_calendar=None,
                    addressbook=None,
                    auto_calendar=False,
                    auto_external=False,
                    auto_contacts=False,
                )
            try:
                await asyncio.to_thread(
                    workers.apply,
                    home,
                    db,
                    workers.desired(old, before),
                    workers.desired(state, after),
                )
            except workers.ServiceError as error:
                raise HTTPException(409, str(error)) from None
            state.pop("worker_error", None)
            await asyncio.to_thread(forget, home, db, provider)
            await asyncio.to_thread(save_settings, home, state)
            return snapshot(home, db, logins)


def forget(home, db, provider):
    with token_lock(home, provider):
        cfg = mailbox.account(home, provider) if provider in mailbox.HOSTS else {}
        workers.forget_cache(db, provider, cfg)
        if provider in auth.SESSIONS:
            for suffix in ("", "-wal", "-shm", "-journal"):
                (home / (auth.SESSIONS[provider] + suffix)).unlink(missing_ok=True)
            if provider == "whatsapp":
                (home / auth.HISTORY).unlink(missing_ok=True)
        else:
            (home / f"{provider}.json").unlink()
