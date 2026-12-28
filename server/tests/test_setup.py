"""Provider fakes only. No live sign-ins, messages or user service commands."""

import asyncio
import json
import sqlite3
import stat
import threading
import time
from contextlib import closing, contextmanager
from types import SimpleNamespace

import httpx
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from telethon import errors

from parallax import mail, mailbox, pair, setup
from parallax import setup_auth as auth
from parallax import setup_workers as workers
from parallax.store import Store

MAIL = {"address": "test@example.invalid", "password": "example-password"}
FOLDERS = {"sent": "Sent Items", "drafts": "Drafts", "archive": "Archive", "trash": "Deleted Items"}


@pytest.fixture
def api(tmp_path, monkeypatch):
    app = FastAPI()
    db = Store(tmp_path)
    setup.install(app, tmp_path, db)
    calls = []
    monkeypatch.setenv("PARALLAX_MANAGE_WATCHERS", "1")
    monkeypatch.delenv("PARALLAX_OUTLOOK_CLIENT_ID", raising=False)
    monkeypatch.setattr(workers.subprocess, "run", lambda command, **kwargs: calls.append(command))

    @contextmanager
    def session(home, cfg):
        assert home != tmp_path
        if cfg["provider"] == "outlook":
            assert mailbox.outlook_token(home, cfg) == "test-access"
        elif cfg["app_password"] != MAIL["password"]:
            raise RuntimeError(cfg["app_password"])

        def select(folder, readonly):
            assert folder == "INBOX" and readonly

        def listing():
            return [((), ".", name) for name in ["INBOX", *FOLDERS.values(), "Projects"]]

        yield SimpleNamespace(select_folder=select, list_folders=listing)

    monkeypatch.setattr(mailbox, "session", session)
    with TestClient(app) as client:
        yield client, db, calls


def account(state, provider):
    return next(row for row in state["connections"] if row["id"] == provider)


def until(client, provider, stage):
    for _ in range(100):
        state = client.get("/v1/setup").json()
        row = account(state, provider)
        if row["stage"] == stage:
            return state
        time.sleep(0.01)
    pytest.fail(f"Expected {stage}, got {row['stage']}")


def test_no_side_effects_and_skip_all(api, tmp_path):
    client, _, calls = api
    state = client.get("/v1/setup").json()
    assert not state["complete"] and not state["background"]
    assert state["mail_model"] == state["chat_model"] == "codex"
    assert state["messaging_model"] == "studio" and state["messaging_shadow"]
    assert not state["mail_shadow"] and not state["chat_full"] and not state["background_full"]
    assert not any(row["connected"] for row in state["connections"])
    assert not (tmp_path / "setup.json").exists()
    for bad in [
        {"complete": True},
        {"timezone": "../root"},
        {"background": "yes"},
        {"history": "forever"},
        {"auto_external": True},
        {"auto_calendar": True},
        {"chat_model": "invalid"},
    ]:
        assert client.put("/v1/setup", json=bad).status_code == 422
    assert client.post("/v1/setup/finish", json={}).json()["complete"]
    assert stat.S_IMODE((tmp_path / "setup.json").stat().st_mode) == 0o600
    assert not calls


def test_link_cannot_activate_or_expose_secrets(api, tmp_path):
    client, db, calls = api
    base = "/v1/setup/gmail"
    assert client.post(base + "/connect", json={}).status_code == 422
    client.post(base + "/connect", json=MAIL | {"password": "intentionally-wrong"})
    error = until(client, "gmail", "error")
    assert "intentionally-wrong" not in json.dumps(error)
    assert not (tmp_path / "gmail.json").exists()
    client.post(base + "/connect", json=MAIL)
    state = until(client, "gmail", "connected")
    assert MAIL["password"] not in json.dumps(state)
    assert account(state, "gmail")["roles"] == FOLDERS
    assert client.post(base + "/connect", json=MAIL).status_code == 409
    assert client.put(base, json={"roles": FOLDERS | {"trash": "Drafts"}}).status_code == 422
    assert client.put(base, json={"roles": FOLDERS | {"archive": "INBOX"}}).status_code == 422
    assert (
        client.put(base, json={"unsubscribe_hosts": ["https://example.invalid"]}).status_code == 422
    )
    address = "alias@example.invalid"
    settings = {
        "allow_changes": True,
        "aliases": [address],
        "signature": "Regards",
        "unsubscribe_hosts": ["list.example.invalid"],
    }
    assert client.put(base, json=settings).status_code == 200
    assert not mailbox.account(tmp_path, "gmail")["allow_changes"]
    assert client.put("/v1/setup", json={"background": True, "chat_full": True}).status_code == 200
    assert not calls
    assert client.post("/v1/setup/finish", json={}).json()["complete"]
    assert calls == [
        ["systemctl", "--user", "enable", "--now", *workers.watchers("gmail"), workers.ATTEND]
    ]
    assert MAIL["password"] not in (tmp_path / "setup.json").read_text()
    cfg = mailbox.account(tmp_path, "gmail")
    assert cfg["signatures"][address] == "Regards" and cfg["allow_changes"]
    with db.db() as conn:
        assert conn.execute("SELECT value FROM preferences WHERE key='attention.start'").fetchone()
    client.put("/v1/setup", json={"background": False})
    with db.db() as conn:
        assert not conn.execute(
            "SELECT value FROM preferences WHERE key='attention.start'"
        ).fetchone()
    assert len(calls) == 1  # Historical learning is still enabled.
    client.put("/v1/setup", json={"history": "none"})
    assert calls[-1][2:] == ["disable", "--now", workers.ATTEND]
    db.stopped("Gmail Sent", "ConnectionError")
    assert "ConnectionError" in account(client.get("/v1/setup").json(), "gmail")["detail"]
    row = {"title": "Example", "source": "Gmail Sent", "body": "Text", "date": "2026-01-01"}
    db.put([row | {"id": "sent", "kind": "mail"}, row | {"id": "save", "kind": "saved"}])
    with db.db() as conn:
        for provider in ("gmail", "icloud"):
            conn.execute(
                "INSERT INTO preferences VALUES(?,?)",
                ("source." + provider, json.dumps({"meta": {"provider": provider}})),
            )
    assert client.delete(base).status_code == 200
    with db.db() as conn:
        assert [
            r[0] for r in conn.execute("SELECT key FROM preferences WHERE key GLOB 'source.*'")
        ] == ["source.icloud"]
    assert not (tmp_path / "gmail.json").exists() and not db.get("sent") and db.get("save")
    assert not db.statuses()
    assert calls[-1][2:] == ["disable", "--now", *workers.watchers("gmail")]
    client.post(base + "/connect", json=MAIL)
    until(client, "gmail", "connected")
    assert calls[-1][2:] == ["enable", "--now", *workers.watchers("gmail")]


def test_failed_service_activation_does_not_report_success(api, tmp_path, monkeypatch):
    client, _, calls = api
    client.post("/v1/setup/gmail/connect", json=MAIL)
    until(client, "gmail", "connected")

    def fail(command, **kwargs):
        calls.append(command)
        if "enable" in command:
            raise OSError

    monkeypatch.setattr(workers.subprocess, "run", fail)
    assert client.post("/v1/setup/finish", json={}).status_code == 409
    state = setup.load(tmp_path)
    assert not state["complete"] and state["worker_error"]
    assert "disable" in calls[-1]


def test_icloud_only_real_collections_and_grants_after_finish(api, tmp_path, monkeypatch):
    client, _, calls = api

    def response(req):
        assert req.method == "PROPFIND"
        card = req.url.host == "contacts.icloud.com"
        service = "carddav" if card else "caldav"
        kind = "addressbook" if card else "calendar"
        if req.headers["Depth"] == "0":
            field = (
                "current-user-principal"
                if b"current-user-principal" in req.content
                else f"c:{kind}-home-set"
            )
            data = f"<{field}><href>/folder/</href></{field}>"
        else:
            data = "".join(
                f"""<response><href>/{name}/</href><propstat><prop>
            <displayname>{name}</displayname>
            <resourcetype><collection/><c:{kind}/></resourcetype>
            <current-user-privilege-set><privilege><{right}/></privilege></current-user-privilege-set>
            </prop></propstat></response>"""
                for name, right in [("Personal", "write"), ("Context", "all"), ("Shared", "read")]
            )
        xml = f'<multistatus xmlns="DAV:" xmlns:c="urn:ietf:params:xml:ns:{service}">{data}</multistatus>'
        return httpx.Response(207, text=xml)

    client_class = httpx.Client
    monkeypatch.setattr(
        auth.httpx,
        "Client",
        lambda **opts: client_class(transport=httpx.MockTransport(response), **opts),
    )
    client.post("/v1/setup/icloud/connect", json=MAIL)
    state = until(client, "icloud", "connected")
    primary, assistant = state["calendars"]
    book = state["addressbooks"][0]
    assert primary["name"] == "Personal" and assistant["name"] == "Context"
    assert "icloud.com" not in json.dumps(state)
    shared = mailbox.account(tmp_path, "icloud")["calendars"][-1]
    assert shared["name"] == "Shared" and not shared["writable"]
    for bad in [
        {"calendar": shared["id"]},
        {"calendar": "https://example.invalid"},
        {"calendar": primary["id"], "assistant_calendar": primary["id"]},
    ]:
        assert client.put("/v1/setup", json=bad).status_code == 422
    changes = {
        "calendar": primary["id"],
        "assistant_calendar": assistant["id"],
        "addressbook": book["id"],
        "auto_contacts": True,
        "auto_calendar": True,
        "auto_external": True,
        "timezone": "Asia/Tokyo",
    }
    assert client.put("/v1/setup", json=changes).status_code == 200
    assert not mailbox.account(tmp_path, "icloud")["auto_calendar"] and not calls
    assert client.post("/v1/setup/finish", json={}).json()["complete"]
    cfg = mailbox.account(tmp_path, "icloud")
    assert cfg["calendar_url"] == mail.BASE + "Personal/"
    assert cfg["assistant_calendar_url"] == mail.BASE + "Context/"
    assert cfg["addressbook_url"] == "https://contacts.icloud.com/Personal/"
    assert cfg["auto_calendar"] and cfg["auto_photos"] and cfg["auto_external"]
    assert "parallax-source@calendar.service" in calls[0]
    state = client.put("/v1/setup", json={"calendar": None}).json()
    assert not state["auto_calendar"] and not state["auto_external"]
    assert "calendar_url" not in mailbox.account(tmp_path, "icloud")
    state = client.delete("/v1/setup/icloud").json()
    assert not state["auto_contacts"] and not state["addressbook"] and not state["calendars"]


def test_outlook_consent_and_polling(api, tmp_path, monkeypatch):
    client, _, calls = api
    monkeypatch.setenv("PARALLAX_OUTLOOK_CLIENT_ID", "example")
    responses = iter(
        [
            (
                200,
                {
                    "verification_uri": "https://example.invalid/login",
                    "user_code": "DISPLAY",
                    "device_code": "private-device",
                    "interval": 1,
                    "expires_in": 120,
                },
            ),
            (400, {"error": "authorization_pending"}),
            (400, {"error": "slow_down"}),
            (
                200,
                {
                    "access_token": "test-access",
                    "refresh_token": "private-refresh",
                    "expires_in": 3600,
                },
            ),
        ]
    )

    async def reply(req):
        status, value = next(responses)
        if req.url.path.endswith("/token"):
            assert b"private-device" in req.content
        else:
            assert b"IMAP.AccessAsUser.All" in req.content
        return httpx.Response(status, json=value)

    delays = []
    approved = threading.Event()

    async def pause(delay):
        delays.append(delay)
        assert await asyncio.to_thread(approved.wait, 2)

    monkeypatch.setattr(auth, "asyncio", SimpleNamespace(sleep=pause))
    original = httpx.AsyncClient
    monkeypatch.setattr(
        auth.httpx,
        "AsyncClient",
        lambda **opts: original(transport=httpx.MockTransport(reply), **opts),
    )
    path = "/v1/setup/outlook"
    assert client.post(path + "/connect", json={"address": MAIL["address"]}).status_code == 200
    state = until(client, "outlook", "link")
    assert account(state, "outlook")["code"] == "DISPLAY" and "private-device" not in json.dumps(
        state
    )
    assert client.post("/v1/setup/finish", json={}).status_code == 409
    approved.set()
    state = until(client, "outlook", "connected")
    assert delays == [1, 1, 6]
    assert account(state, "outlook")["connected"] and "private-refresh" not in json.dumps(state)
    assert mailbox.account(tmp_path, "outlook")["refresh_token"] == "private-refresh"
    assert not calls


def test_telegram_second_factor_and_disconnect(api, tmp_path, monkeypatch):
    client, _, calls = api
    number = "+12025550123"

    class Telegram:
        def __init__(self, home, app):
            assert app == (123456, "ab" * 16)
            with closing(sqlite3.connect(home / "telegram.session")) as db:
                db.execute("CREATE TABLE session (token TEXT)")

        async def connect(self):
            pass

        async def send_code_request(self, phone):
            assert phone == number
            return SimpleNamespace(phone_code_hash="example")

        async def sign_in(self, **values):
            if "code" in values:
                assert values["code"] == "12345"
                raise errors.SessionPasswordNeededError(None)
            assert values["password"] == "test-password"

        async def is_user_authorized(self):
            return True

        async def disconnect(self):
            pass

    monkeypatch.setattr(pair, "telegram", Telegram)
    path = "/v1/setup/telegram"
    assert client.post(path + "/connect", json={"phone": number}).status_code == 422
    client.post(
        path + "/connect", json={"phone": number, "api_id": "123456", "api_hash": "ab" * 16}
    )
    until(client, "telegram", "code")
    assert client.post(path + "/confirm", json={"password": "x"}).status_code == 422
    client.post(path + "/confirm", json={"code": "12345"})
    until(client, "telegram", "password")
    client.post(path + "/confirm", json={"password": "test-password"})
    state = until(client, "telegram", "connected")
    assert state["telegram_registered"] and not calls
    assert "ab" * 16 not in json.dumps(state) and "test-password" not in json.dumps(state)
    assert stat.S_IMODE((tmp_path / "telegram.session").stat().st_mode) == 0o600
    client.delete(path)
    assert (tmp_path / "telegram.json").exists() and not (tmp_path / "telegram.session").exists()


def test_whatsapp_cancel_and_pair_history_only_on_finish(api, tmp_path, monkeypatch):
    from neonize.aioze import client as wa_client
    from neonize.aioze.events import ConnectedEv, HistorySyncEv
    from neonize.proto import Neonize_pb2 as wa

    client, db, calls = api
    approval = threading.Event()
    history = wa.HistorySync()
    chat = history.Data.conversations.add()
    chat.ID = "thread@example.invalid"
    message = chat.messages.add().message
    message.key.ID = "fixture"
    message.messageTimestamp = 1800000000
    message.message.conversation = "History"
    key = mail.identifier("WhatsApp", chat.ID, "fixture")

    class LinkedDevice:
        def __init__(self, path):
            self.path = path
            self.callbacks = {}
            self.event = lambda name: lambda fn: self.callbacks.setdefault(name, fn)
            self.event.qr = self.event("qr")
            self.pairing = False

        async def PairPhone(self, phone, notify):
            assert phone == "12025550123" and notify
            self.pairing = True
            return "DISPLAY"

        async def run(self):
            await self.callbacks["qr"](self, b"test-qr")
            if self.pairing:
                assert await asyncio.to_thread(approval.wait, 2)
                with closing(sqlite3.connect(self.path)) as saved:
                    saved.execute("CREATE TABLE session (device TEXT)")
                await self.callbacks[ConnectedEv](self, None)
                await self.callbacks[HistorySyncEv](self, history)
            await asyncio.Event().wait()

        async def connect(self):
            return asyncio.create_task(self.run())

        async def disconnect(self):
            pass

    monkeypatch.setattr(wa_client, "NewAClient", LinkedDevice)
    monkeypatch.setattr(auth, "HISTORY_WINDOW", 0.01)
    path = "/v1/setup/whatsapp"
    client.post(path + "/connect", json={})
    assert account(until(client, "whatsapp", "link"), "whatsapp")["qr"].startswith("iVBOR")
    assert client.delete(path).status_code == 200
    assert not (tmp_path / "whatsapp.db").exists()
    client.post(path + "/connect", json={"phone": "+1 (202) 555-0123"})
    assert account(until(client, "whatsapp", "link"), "whatsapp")["code"] == "DISPLAY"
    approval.set()
    until(client, "whatsapp", "connected")
    assert not calls and not db.get(key)
    client.put("/v1/setup", json={"background": True})
    client.post("/v1/setup/finish", json={})
    assert db.get(key)["body"] == "History" and not (tmp_path / auth.HISTORY).exists()
    with db.db() as conn:
        assert not conn.execute("SELECT 1 FROM attention").fetchone()


def test_owner_only_setup_in_main_app(tmp_path):
    from parallax.api import make_app

    token = "example" * 6
    auth.save(tmp_path / "setup.json", {"complete": False})
    with TestClient(make_app(tmp_path, token)) as client:
        assert client.get("/v1/setup").status_code == 401
        assert client.post("/v1/setup/finish", json={}).status_code == 401
        client.headers["Authorization"] = f"Bearer {token}"
        response = client.get("/v1/setup")
        assert response.headers["cache-control"] == "no-store" and not response.json()["complete"]
        assert client.post("/v1/chat", json={}).status_code == 409
        assert client.get("/v1/mail/accounts").status_code == 409
        assert client.post("/v1/setup/finish", json={}).json()["complete"]


def test_manual_folder_choices_activate_only_after_all_roles(api, tmp_path):
    client, _, calls = api
    incomplete = FOLDERS.copy()
    incomplete.pop("sent")
    auth.save(
        tmp_path / "gmail.json",
        {
            "address": MAIL["address"],
            "folders": incomplete,
            "available_folders": [*FOLDERS.values(), "Sent Mail"],
        },
    )
    assert client.post("/v1/setup/finish", json={}).status_code == 409
    assert not calls and not setup.load(tmp_path)["complete"]
    assert client.put("/v1/setup/gmail", json={"roles": FOLDERS}).status_code == 200
    assert client.post("/v1/setup/finish", json={}).json()["complete"]
    assert (
        client.put("/v1/setup/gmail", json={"roles": FOLDERS | {"sent": "Sent Mail"}}).status_code
        == 200
    )
    assert calls[-2][2:] == ["disable", "--now", "parallax-source@gmail-sent.service"]
    assert calls[-1][2:] == ["enable", "--now", "parallax-source@gmail-sent.service"]
