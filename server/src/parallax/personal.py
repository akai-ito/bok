"""Private owner notes, explicit tool availability and content-free APNs alerts."""

import json
import os
import pwd
import re
import time

import httpx
import jwt
from fastapi import HTTPException
from pydantic import BaseModel, Field, SecretStr


class Memory(BaseModel):
    profile: str = Field(max_length=6000)
    voice: str = Field(max_length=3000)


class Registration(BaseModel):
    token: SecretStr
    sandbox: bool


def notes(db):
    with db.db() as c:
        row = c.execute("SELECT value FROM preferences WHERE key='personal.notes'").fetchone()
    return Memory.model_validate_json(row[0]) if row else Memory(profile="", voice="")


def shell_enabled():
    user = os.getenv("PARALLAX_SHELL_USER", "")
    if os.getenv("PARALLAX_ALLOW_SHELL") != "1" or not re.fullmatch("[a-z_][a-z0-9_-]*", user):
        return False
    try:
        account = pwd.getpwnam(user)
        return account.pw_uid not in (0, os.geteuid()) and account.pw_dir not in {
            "/",
            os.path.expanduser("~"),
        }
    except KeyError:
        return False


def push_config(home):
    file = home / "apns.json"
    if not file.is_file() or file.stat().st_mode & 0o077:
        raise ValueError("APNs requires an owner-only configuration.")
    cfg = json.loads(file.read_text())
    if not all(cfg.get(k) for k in ("team", "topic", "key_id", "private_key")):
        raise ValueError("Invalid APNs configuration.")
    return cfg


def install(app, home, db):
    @app.get("/v1/personal")
    def read():
        return {"memory": notes(db), "shell": shell_enabled()}

    @app.put("/v1/personal")
    def change(memory: Memory):
        with db.db() as c:
            c.execute(
                "INSERT OR REPLACE INTO preferences VALUES('personal.notes',?)",
                (memory.model_dump_json(),),
            )
        return memory

    @app.post("/v1/push")
    def register(device: Registration):
        try:
            push_config(home)
        except (OSError, ValueError):
            raise HTTPException(409, "Set up Apple Push for this server.") from None
        token = device.token.get_secret_value()
        if not (
            32 <= len(token) <= 512
            and len(token) % 2 == 0
            and all(x in "0123456789abcdef" for x in token)
        ):
            raise HTTPException(422, "Invalid notification token.")
        with db.db() as c:
            c.execute(
                "INSERT OR REPLACE INTO preferences VALUES('personal.push',?)",
                (json.dumps({"token": token, "sandbox": device.sandbox}),),
            )
        return {"enabled": True}

    @app.delete("/v1/push")
    def remove():
        with db.db() as c:
            c.execute("DELETE FROM preferences WHERE key='personal.push'")
        return {"enabled": False}

    @app.get("/v1/updates")
    def updates():
        with db.db() as c:
            row = c.execute("""SELECT thread,date FROM turns WHERE thread=(SELECT value FROM preferences WHERE key='updates.thread')
                          ORDER BY date DESC LIMIT 1""").fetchone()
        if not row:
            raise HTTPException(404, "No updates yet.")
        return {
            "id": row[0],
            "title": "Assistant Updates",
            "source": "Bok",
            "kind": "chat",
            "body": "",
            "date": row[1],
        }


def notify(db):
    with db.db() as c:
        rec = c.execute("SELECT value FROM preferences WHERE key='personal.push'").fetchone()
    if not rec:
        return
    try:
        device = json.loads(rec[0])
        cfg = push_config(db.path.parent)
        host = "api.sandbox.push.apple.com" if device["sandbox"] else "api.push.apple.com"
        auth = jwt.encode(
            {"iss": cfg["team"], "iat": int(time.time())},
            cfg["private_key"],
            algorithm="ES256",
            headers={"kid": cfg["key_id"]},
        )
        with httpx.Client(http2=True, timeout=8, trust_env=False) as client:
            result = client.post(
                "https://" + host + "/3/device/" + device["token"],
                headers={
                    "authorization": "bearer " + auth,
                    "apns-topic": cfg["topic"],
                    "apns-push-type": "alert",
                    "apns-collapse-id": "bok-updates",
                },
                json={
                    "aps": {"alert": {"title": "Bok", "body": "New assistant update"}},
                    "bok_updates": True,
                },
            )
        if result.status_code == 410:
            with db.db() as c:
                c.execute(
                    "DELETE FROM preferences WHERE key='personal.push' AND value=?", (rec[0],)
                )
        if result.status_code != 200:
            db.stopped("Push", "Apple response " + str(result.status_code))
            return
        db.status("Push", 1, "Accepted by Apple")
    except Exception as e:  # noqa: BLE001 - delivery is independent of the committed update
        db.stopped("Push", type(e).__name__)
