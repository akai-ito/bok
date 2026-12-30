import base64
import json
import os
import re
import time

import httpx
import jwt
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException
from pydantic import BaseModel, Field, SecretStr

from . import memory as notebook


class Memory(BaseModel):
    profile: str = Field(max_length=6000)
    voice: str = Field(max_length=3000)


class Registration(BaseModel):
    token: SecretStr
    sandbox: bool
    preview_key: SecretStr | None = None


def notes(db):
    root = db.path.parent / "memory"

    def field(name):
        file = root / (name + ".md")
        return notebook.parse(file)["body"] if file.is_file() else ""

    return Memory(profile=field("profile"), voice=field("voice"))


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
        from . import setup

        return {"memory": notes(db), "shell": setup.load(home)["chat_full"]}

    @app.put("/v1/personal")
    def change(memory: Memory):
        from pathlib import Path

        with notebook.locked(home) as root:
            notebook.save(
                root,
                {
                    Path("profile.md"): "# Profile\n\n" + memory.profile,
                    Path("voice.md"): "# Writing style\n\n" + memory.voice,
                },
            )
        return memory

    @app.post("/v1/push")
    def register(device: Registration):
        try:
            push_config(home)
        except (OSError, ValueError):
            raise HTTPException(409, "Set up Apple Push for this server.") from None
        token = device.token.get_secret_value()
        key = device.preview_key.get_secret_value() if device.preview_key else None
        if key is not None:
            try:
                if len(base64.b64decode(key, validate=True)) != 32:
                    raise ValueError
            except ValueError:
                raise HTTPException(422, "Invalid preview key.") from None
        if not (
            32 <= len(token) <= 512
            and len(token) % 2 == 0
            and all(x in "0123456789abcdef" for x in token)
        ):
            raise HTTPException(422, "Invalid notification token.")
        with db.db() as c:
            c.execute(
                "INSERT OR REPLACE INTO preferences VALUES('personal.push',?)",
                (json.dumps({"token": token, "sandbox": device.sandbox, "preview_key": key}),),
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
            row = c.execute("""SELECT thread,date,id FROM turns WHERE thread=(SELECT value FROM preferences WHERE key='updates.thread') AND json_extract(result, '$.update')=1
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
            "meta": {"match": row[2]},
        }


def preview_text(text, limit):
    text = re.sub(r"!\[[^\]]*\]\([^)]+\)", "", text[:4000])
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"(?m)^\s*(?:#{1,6}|[-*>])\s+", "", text)
    text = re.sub(r"(?:https?://|bok-upload:)\S+|\*\*|__|`", "", text)
    text = " ".join(text.split())
    if len(text) > limit:
        return (text[:limit].rsplit(" ", 1)[0] or text[:limit]).rstrip(".,") + "…"
    return text


def alert(db, device, thread, result):
    payload = {
        "aps": {
            "alert": {
                "title": "Bok",
                "body": "Your answer is ready" if thread else "New assistant update",
            }
        },
        **({"bok_thread": thread} if thread else {"bok_updates": True}),
    }
    if not device.get("preview_key") or not result or result.get("status") != "complete":
        return payload
    with db.db() as conn:
        row = conn.execute(
            "SELECT c.title,t.answer,t.thread FROM turns t JOIN chats c ON t.thread=c.id "
            "WHERE t.id=? AND c.archived=0",
            (result.get("preview_turn"),),
        ).fetchone()
    if not row or (thread and row[2] != thread) or (not thread and not result.get("update")):
        return payload
    title = (preview_text(row[0] or "", 65) or "New reply") if thread else "Assistant Updates"
    body = preview_text(row[1], 185)
    message = json.dumps(
        {"title": title, "body": body or "Open the answer in Bok."}, ensure_ascii=False
    )
    nonce = os.urandom(12)
    aes = AESGCM(base64.b64decode(device["preview_key"], validate=True))
    sealed = nonce + aes.encrypt(nonce, message.encode(), (thread or "updates").encode())
    payload["bok_preview"] = base64.b64encode(sealed).decode()
    payload["aps"]["mutable-content"] = 1
    return payload


def notify(db, thread=None, *, result=None):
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
            response = client.post(
                "https://" + host + "/3/device/" + device["token"],
                headers={
                    "authorization": "bearer " + auth,
                    "apns-topic": cfg["topic"],
                    "apns-push-type": "alert",
                    "apns-collapse-id": "bok-" + thread if thread else "bok-updates",
                },
                json=alert(db, device, thread, result),
            )
        if response.status_code == 410:
            with db.db() as c:
                c.execute(
                    "DELETE FROM preferences WHERE key='personal.push' AND value=?", (rec[0],)
                )
        if response.status_code != 200:
            db.stopped("Push", "Apple response " + str(response.status_code))
            return
        db.status("Push", 1, "Accepted by Apple")
    except Exception as e:  # noqa: BLE001 - delivery is independent of the committed update
        db.stopped("Push", type(e).__name__)
