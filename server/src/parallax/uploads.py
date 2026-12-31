"""Chat uploads. Only validated regular turns get persistent files."""

import base64
import io
import json
import unicodedata
from contextlib import ExitStack
from pathlib import Path

from fastapi import HTTPException
from PIL import Image
from pydantic import BaseModel, ConfigDict, Field

from parallax.prompts import render

from . import agent, tools_files

MAX_COUNT = 24
MAX_MIB = tools_files.CHAT_FILE_MIB
MAX_BYTES = MAX_MIB * 1024**2
# Several encoders escape each slash in standard base64. Allow that plus JSON overhead.
REQUEST_LIMIT = 2 * (MAX_BYTES // 3 + MAX_COUNT) * 4 + 2_000_000
IMAGES = {".jpg": "JPEG", ".jpeg": "JPEG", ".png": "PNG"}
TEXT = {".txt", ".md", ".csv", ".json"}


class Upload(BaseModel):
    model_config = ConfigDict(extra="forbid")
    name: str = Field(min_length=1, max_length=240)
    data: str = Field(min_length=1, repr=False)


def photo_links(files: list[dict], previous: list[dict]) -> dict[str, list[str]]:
    """Current uploads use positions in this turn. Saved photos use persistent IDs."""
    current = [
        f"bok-upload:{i}"
        for i, item in enumerate(files, 1)
        if Path(item["name"]).suffix.lower() in IMAGES
    ]
    prior = [
        f"bok-upload:{item['id']}"
        for turn in previous
        for item in turn.get("uploads", [])
        if Path(item["name"]).suffix.lower() in IMAGES
    ]
    links = {}
    if current:
        links["current"] = current
    if prior:
        links["prior"] = prior
    return links


def validate(suffix, data):
    if suffix in TEXT:
        if b"\x00" in data:
            raise ValueError
        data.decode("utf-8")
    elif suffix in IMAGES:
        with Image.open(io.BytesIO(data), formats=[IMAGES[suffix]]) as img:
            if img.width * img.height > 50_000_000:
                raise ValueError
            if img.format == "JPEG":
                # JPEG's verify() does not read the compressed scan.
                img.draft("RGB", (1024, 1024))
                img.load()
            else:
                img.verify()
    elif suffix == ".pdf":
        if not data.startswith(b"%PDF-"):
            raise ValueError
        with agent.open_pdf(data) as doc:
            if not len(doc):
                raise ValueError
    else:
        raise HTTPException(422, "Choose a JPEG, PNG, PDF or UTF-8 TXT, MD, CSV or JSON file.")


def decode(uploads):
    remaining = MAX_BYTES
    decoded = []
    for item in uploads:
        name = item.name
        if (
            name.startswith(".")
            or not name.strip()
            or "/" in name
            or "\\" in name
            or any(unicodedata.category(c) in {"Cc", "Cf", "Cs", "Zl", "Zp"} for c in name)
            or len(name.encode()) > 240
        ):
            raise HTTPException(422, "Choose a plain filename without paths or control characters.")
        if len(item.data) > ((remaining + 2) // 3) * 4:
            raise HTTPException(413, f"Uploads exceed {MAX_MIB} MiB.")
        try:
            data = base64.b64decode(item.data, validate=True)
            if not data or base64.b64encode(data).decode() != item.data:
                raise ValueError
        except ValueError:
            raise HTTPException(422, "Invalid or empty file data.") from None
        remaining -= len(data)
        if remaining < 0:
            raise HTTPException(413, f"Uploads exceed {MAX_MIB} MiB.")
        try:
            validate(Path(name).suffix.lower(), data)
        except HTTPException:
            raise
        except Exception:  # noqa: BLE001 - never include file contents or parser diagnostics
            raise HTTPException(422, "Unreadable file. Check its format and try again.") from None
        decoded.append((name, data))
    return decoded


def remove_snapshot(home, item):
    folder = home / "exports" / item["id"]
    if not folder.parent.is_symlink() and folder.exists() and not folder.is_symlink():
        (folder / item["name"]).unlink(missing_ok=True)
        folder.rmdir()


def save(home, decoded, cleanup: ExitStack):
    files = []
    for name, data in decoded:
        path = tools_files.export(home, data, name, "application/octet-stream")["path"]
        cleanup.callback(tools_files.remove_export, home, path)
        item = agent.snapshot(home, path, data, name)
        cleanup.callback(remove_snapshot, home, item)
        files.append(item)
    return files


def remove_thread(home, db, thread):
    with db.db() as conn:
        rows = conn.execute(
            """SELECT u.value FROM turns t, json_each(t.result, '$.uploads') u
               WHERE t.thread=?""",
            (thread,),
        )
        for row in rows:
            item = json.loads(row[0])
            remove_snapshot(home, item)
            tools_files.remove_export(home, item["path"])


class Reader:
    """Expose only submitted bytes to a turn without personal tools, including temporary chat."""

    full = False

    def __init__(self, decoded, metadata):
        self.data = {item["path"]: data for item, (_, data) in zip(metadata, decoded, strict=True)}

    def catalog(self, studio=False):
        return [agent.INSPECT_FILE]

    def instructions(self):
        return render("chat/reader.md")

    def call(self, name, args):
        if name != "inspect_file" or not isinstance(args, dict):
            return '{"error":"Only inspect_file is available."}', None, False
        try:
            path = args["path"]
            info, image = agent.inspect_bytes(path, self.data[path], args.get("page", 1))
            return json.dumps(info, ensure_ascii=False), image, True
        except Exception:  # noqa: BLE001 - keep parser errors and file data private
            return '{"error":"Choose an uploaded file path and a valid page number."}', None, False
