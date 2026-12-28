"""Local enrolment only. Open through an SSH tunnel on a trusted workstation."""

import asyncio
import io
import json
import logging
import os
import re
import secrets
import time
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import parse_qs

import segno
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import HTMLResponse, Response
from telethon import TelegramClient, errors

HOME = Path(os.environ.get("PARALLAX_HOME", "~/.local/share/parallax")).expanduser()
CREDENTIALS = HOME / "telegram.json"
PORT = 18746
ORIGIN = f"http://127.0.0.1:{PORT}"


def read_app():
    app = json.loads(CREDENTIALS.read_text())
    return int(app["api_id"]), app["api_hash"]


def telegram(home=None, app_credentials=None):
    return TelegramClient(
        str((home or HOME) / "telegram"),
        *(app_credentials or read_app()),
        device_model="Parallax",
        app_version="0.1",
        system_version="Linux",
        receive_updates=True,
        auto_reconnect=False,
        connection_retries=1,
    )


class Pair:
    def __init__(self):
        self.codes = {}
        self.ticket = secrets.token_urlsafe(32)
        self.expiry = time.monotonic() + 600
        self.session = None
        self.state = {
            "telegram": "Ready" if CREDENTIALS.exists() else "Application required",
            "whatsapp": "Ready",
        }
        self.running = {}
        self.passwords = asyncio.Queue(maxsize=1)
        self.active = True

    def show(self, service, data):
        buf = io.BytesIO()
        segno.make_qr(data, error="m").save(buf, kind="png", scale=8, border=4)
        self.codes[service] = buf.getvalue()
        self.state[service] = "Scan with your phone"

    def status(self, service, value):
        self.codes.pop(service, None)
        self.state[service] = value

    async def tg(self):
        client = telegram()
        try:
            await client.connect()
            if not await client.is_user_authorized():
                for _ in range(10):
                    challenge = await client.qr_login()
                    self.show("telegram", challenge.url)
                    try:
                        await challenge.wait()
                    except TimeoutError:
                        continue
                    except errors.SessionPasswordNeededError:
                        self.status("telegram", "Two-step verification")
                        try:
                            password = await asyncio.wait_for(self.passwords.get(), 180)
                            await client.sign_in(password=password)
                        finally:
                            password = None
                    break
            self.status("telegram", "Connected" if await client.is_user_authorized() else "Expired")
        finally:
            await client.disconnect()

    async def wa(self):
        from neonize.aioze.client import NewAClient
        from neonize.aioze.events import ConnectedEv, LoggedOutEv

        client = NewAClient(str(HOME / "whatsapp.db"))
        done = asyncio.Event()

        @client.event.qr
        async def code(_, data):
            self.show("whatsapp", data)

        @client.event(ConnectedEv)
        async def connected(*_):
            self.status("whatsapp", "Connected")
            done.set()

        @client.event(LoggedOutEv)
        async def logged_out(*_):
            self.status("whatsapp", "Logged out")
            done.set()

        task = await client.connect()
        try:
            waiting = asyncio.create_task(done.wait())
            await asyncio.wait([task, waiting], timeout=150, return_when=asyncio.FIRST_COMPLETED)
            if task.done():
                task.result()
            if not done.is_set():
                self.status("whatsapp", "Expired")
            else:
                await asyncio.sleep(4)
        finally:
            waiting.cancel()
            await client.disconnect()
            if not task.done():
                task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    async def begin(self, service):
        try:
            if service == "telegram":
                await self.tg()
            else:
                await self.wa()
        except Exception as exc:  # noqa: BLE001 - never expose account details in the setup page
            self.status(service, "Stopped · " + type(exc).__name__)


pair = Pair()


@asynccontextmanager
async def lifecycle(_):
    yield
    for task in pair.running.values():
        task.cancel()
    await asyncio.gather(*pair.running.values(), return_exceptions=True)
    pair.codes.clear()


app = FastAPI(lifespan=lifecycle, docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def local_only(req: Request, call_next):
    if req.headers.get("host") != ORIGIN.split("//")[1]:
        return Response(status_code=403)
    if req.method != "GET" and req.headers.get("origin") != ORIGIN:
        return Response(status_code=403)
    now = time.monotonic()
    if now > pair.expiry:
        pair.codes.clear()
        return Response("Setup expired. Start a new pairing session.", status_code=403)
    if req.url.path not in ("/", "/unlock") and (
        not pair.session
        or not secrets.compare_digest(
            req.cookies.get("pxsetup", "").encode(), pair.session.encode()
        )
    ):
        return Response(status_code=403)
    r = await call_next(req)
    r.headers["Cache-Control"] = "no-store"
    r.headers["Content-Security-Policy"] = (
        "default-src 'self'; frame-ancestors 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'self'; base-uri 'none'"
    )
    r.headers["Referrer-Policy"] = "same-origin"
    return r


@app.get("/")
async def page(req: Request):
    if pair.session and secrets.compare_digest(
        req.cookies.get("pxsetup", "").encode(), pair.session.encode()
    ):
        return HTMLResponse(Path(__file__).with_name("pair.html").read_text())
    return HTMLResponse("""<!doctype html><meta charset="utf-8"><title>Parallax</title>
    <style>body{background:black;color:white;font:18px system-ui;max-width:32rem;margin:15vh auto}input,button{font:inherit;padding:8px;border-radius:12px}</style>
    <h1>Connect your accounts</h1><p>Enter the one-time code from your server.</p>
    <form method="post" action="/unlock"><input name="ticket" type="password" required autocomplete="off" aria-label="One-time code"><button>Continue</button></form>""")


@app.post("/unlock")
async def unlock(req: Request):
    code = (await form(req)).get("ticket", "")
    if pair.session or not secrets.compare_digest(code.encode(), pair.ticket.encode()):
        return Response("Invalid or used code.", 403)
    pair.session = secrets.token_hex(32)
    pair.ticket = ""
    pair.expiry = time.monotonic() + 900
    r = Response(status_code=303, headers={"Location": "/"})
    r.set_cookie("pxsetup", pair.session, httponly=True, samesite="strict", max_age=900)
    return r


@app.get("/state")
async def state():
    if all(v == "Connected" for v in pair.state.values()):
        pair.expiry = min(pair.expiry, time.monotonic() + 10)
    return {"state": pair.state, "registered": CREDENTIALS.exists()}


async def form(r):
    raw = await r.body()
    if len(raw) > 2048:
        raise HTTPException(400)
    return {k: v[0] for k, v in parse_qs(raw.decode(), max_num_fields=3).items()}


@app.post("/register")
async def register(r: Request):
    values = await form(r)
    ident = values.get("id", "").strip()
    key = values.get("key", "").strip()
    if not re.fullmatch(r"[1-9][0-9]{3,10}", ident) or not re.fullmatch("[a-fA-F0-9]{32}", key):
        return Response("Check the two values. Nothing was saved.", 400)
    try:
        with os.fdopen(os.open(CREDENTIALS, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            json.dump({"api_id": int(ident), "api_hash": key}, f)
            f.flush()
            os.fsync(f.fileno())
    except FileExistsError:
        return Response("Application already configured.", 409)
    if read_app() != (int(ident), key):
        raise HTTPException(500)
    pair.state["telegram"] = "Ready"
    return {"ok": True}


@app.post("/start/{service}")
async def start(service: str):
    if service not in pair.state:
        raise HTTPException(404)
    if service == "telegram" and not CREDENTIALS.exists():
        raise HTTPException(409)
    if service in pair.running and not pair.running[service].done():
        raise HTTPException(409)
    pair.status(service, "Connecting")
    pair.running[service] = asyncio.create_task(pair.begin(service))
    return {"ok": True}


@app.post("/password")
async def password(r: Request):
    if pair.state["telegram"] != "Two-step verification" or pair.passwords.full():
        raise HTTPException(409)
    entry = (await form(r)).get("password")
    if not entry:
        raise HTTPException(400)
    pair.status("telegram", "Verifying")
    pair.passwords.put_nowait(entry)
    return {"ok": True}


@app.get("/code/{service}")
async def qr(service: str):
    if service not in pair.codes:
        raise HTTPException(404)
    return Response(pair.codes[service], media_type="image/png")


def main():
    import uvicorn

    os.umask(0o077)
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    logging.disable(logging.INFO)
    if not os.isatty(1):
        raise SystemExit("Start account pairing from an interactive terminal.")
    print("One-time code (expires in 10 minutes)", pair.ticket, flush=True)
    uvicorn.run(app, host="127.0.0.1", port=PORT, access_log=False, log_level="warning")


if __name__ == "__main__":
    main()
