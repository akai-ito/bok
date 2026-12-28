"""Private owner notes, explicit tool availability and content-free APNs alerts."""

import json
import time

import httpx
import jwt
from fastapi import HTTPException
from pydantic import BaseModel, Field, SecretStr

from . import memory as notebook


class Memory(BaseModel):
    profile: str = Field(max_length=6000)
    voice: str = Field(max_length=3000)


class Registration(BaseModel):
    token: SecretStr
    sandbox: bool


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


def alert_body(thread, result):
    """Only fixed labels and numeric summaries may leave the server in an alert."""
    summary = "Your answer is ready" if thread else "New assistant update"
    if not result or result.get("status") != "complete":
        return summary
    details = []
    if thread:
        elapsed = result.get("elapsed")
        if type(elapsed) in (int, float) and 0 <= elapsed < 86400:
            minutes, seconds = divmod(round(elapsed), 60)
            duration = f"{minutes}m" if minutes else ""
            if seconds:
                duration = f"{duration} {seconds}s".strip()
            summary = "Answered in " + (duration or "under a second")
        panel = result.get("panel")
        if panel:
            names = {
                "Checklist": "Checklist",
                "Chart": "Chart",
                "VegaChart": "Chart",
                "Timeline": "Timeline",
                "Comparison": "Comparison",
            }
            for node in panel.get("createSurface", {}).get("components", []):
                label = names.get(node.get("component"))
                if label and label not in details:
                    details.append(label)
                if len(details) == 2:
                    break
        links = result.get("citations")
        if isinstance(links, list) and links:
            details.append("1 source" if len(links) == 1 else f"{len(links)} sources")
    files = result.get("files")
    if isinstance(files, (list, tuple)) and files:
        details.append("1 file" if len(files) == 1 else f"{len(files)} files")
    return " · ".join([summary, *details])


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
                json={
                    "aps": {
                        "alert": {
                            "title": "Bok",
                            "body": alert_body(thread, result),
                        }
                    },
                    **({"bok_thread": thread} if thread else {"bok_updates": True}),
                },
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
