import base64
import io
import json
import subprocess
import threading
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path
from uuid import UUID
from zoneinfo import ZoneInfo

import pypdfium2 as pdfium
from fastapi import HTTPException
from fastapi.responses import FileResponse
from PIL import Image, ImageOps

from parallax.database import files
from parallax.prompts import render

from . import memory, monitoring, setup, tools_files
from .mailbox import MailError
from .store import stamp


def function(tool_name, description, required=(), **kwargs):
    return {
        "name": tool_name,
        "description": description,
        "parameters": {
            "type": "object",
            "properties": {k: {"type": v} for k, v in kwargs.items()},
            "required": list(required),
            "additionalProperties": False,
        },
    }


def install(app, home):
    @app.get("/v1/files/{id:uuid}")
    def download(id: UUID):
        with app.state.store.db() as conn:
            row = files.find(conn, str(id))
        if row is None:
            raise HTTPException(404)
        path = tools_files.object_path(home, row["sha256"])
        if path.is_symlink() or not path.is_file() or path.stat().st_size != row["bytes"]:
            raise HTTPException(404)
        return FileResponse(
            path, filename=row["name"], media_type=tools_files.media_type(row["mime"])
        )


def snapshot(db, path, data, filename, *, role="published"):
    import mimetypes

    mime = mimetypes.guess_type(filename)[0] or "application/octet-stream"
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        digest = tools_files.store(db.path.parent, data)
        key = files.add(
            conn, digest=digest, size=len(data), name=filename, mime=mime, role=role, path=path
        )
    return {"id": key, "name": filename, "bytes": len(data), "path": path}


INSPECT_FILE = function(
    "inspect_file",
    "Read a workspace image, PDF page (1-based), or text in 18k character pages.",
    ["path"],
    path="string",
    page="integer",
)


_pdf_lock = threading.Lock()


@contextmanager
def open_pdf(data):
    # PDFium shares process-wide state. Hold the lock through rendering and close.
    with _pdf_lock, pdfium.PdfDocument(data) as doc:
        yield doc


def inspect(home, path, page=1):
    data = tools_files.load(home, path, tools_files.CHAT_FILE_MIB * 1024**2)
    return inspect_bytes(path, data, page)


def inspect_bytes(path, data, page=1):
    if type(page) is not int or page < 1:
        raise ValueError("Choose a valid page number starting at 1.")
    if data.startswith(b"%PDF") and not path.lower().endswith((".txt", ".csv", ".json", ".md")):
        with open_pdf(data) as doc:
            if not 1 <= page <= len(doc):
                raise ValueError("Choose a valid page number starting at 1.")
            sheet = doc[page - 1]
            info = {
                "pages": len(doc),
                "page": page,
                "text": sheet.get_textpage().get_text_bounded()[:18000],
            }
            img = sheet.render(scale=min(3, 2200 / max(sheet.get_size()))).to_pil().copy()
    elif path.lower().endswith((".ics", ".txt", ".csv", ".json", ".md", ".vcf")):
        text = data.decode(errors="replace")
        pages = max(1, (len(text) + 17999) // 18000)
        if page > pages:
            raise ValueError("Choose a valid page number.")
        return {"text": text[(page - 1) * 18000 : page * 18000], "page": page, "pages": pages}, None
    else:
        img = ImageOps.exif_transpose(Image.open(io.BytesIO(data)))
        img.thumbnail((2200, 2200))
        info = {"size": img.size}
    out = io.BytesIO()
    img.convert("RGB").save(out, "JPEG", quality=92)
    return info, base64.b64encode(out.getvalue()).decode()


class Assistant:
    def __init__(self, home, db, turn, *, background=False, draft=False, allow_shell=True):
        self.home, self.db, self.turn = home, db, turn
        self.settings = setup.load(home)
        self.background = background
        self.draft = draft
        self.full = (
            allow_shell
            and self.settings["background_full" if background else "chat_full"]
            and not draft
        )
        self.workspace = home / "workspace"
        self.workspace.mkdir(mode=0o700, exist_ok=True)
        self.files = []
        self.log = []
        self.public_topics = []

    def attach_discovery(self, item):
        from .discovery_context import checked_link, topic_category

        # Only the subject in a server-verified Discovery key has been shared
        # publicly already. Never pass the attachment's body or rationale.
        if (
            item["kind"] == "discovery"
            and topic_category(item)
            and checked_link(item["meta"].get("link"))
        ):
            self.public_topics.append(item["meta"]["topic"])

    def instructions(self):
        zone = self.settings["timezone"]
        date = datetime.now(ZoneInfo(zone)).isoformat(timespec="minutes")
        return render(
            "shared/account.md.j2",
            local_time=date,
            timezone=zone,
            background=self.background,
            draft=self.draft,
            full=self.full,
        )

    def catalog(self, studio=False):
        from . import tools

        items = list(tools.catalog())
        if self.draft:
            items = [
                t for t in items if t["name"] in ("search_sources", "open_item", "mailbox_info")
            ]
        items.append(INSPECT_FILE)
        if not self.draft:
            items.extend(
                [
                    function(
                        "write_page",
                        "Write complete Markdown body. Include id and latest revision when replacing a page.",
                        ["title", "body"],
                        title="string",
                        body="string",
                        id="string",
                        revision="string",
                    ),
                    function(
                        "publish_file",
                        "Attach a workspace file to this answer for preview and sharing.",
                        ["path"],
                        path="string",
                        name="string",
                    ),
                    function(
                        "activity_log",
                        "Recent background turns with original exchanges, actions and outcomes. Pass turn for its detailed tool activity.",
                        turn="string",
                        offset="integer",
                        limit="integer",
                    ),
                ]
            )
        if studio and self.full:
            items.append(
                function(
                    "shell",
                    "Run a shell command as the server user from the workspace with network access. Never send messages.",
                    ["command"],
                    command="string",
                )
            )
        return items

    def run(self, name, args):
        from . import tools

        if name == "write_page":
            if args.get("id") and not args.get("revision"):
                raise ValueError("Read the page and include its revision.")
            if args.get("id"):
                args = dict(args, id=args["id"].removeprefix("memory-"))
            return {"id": "memory-" + memory.edit(self.home, **args)}
        if name == "activity_log":
            with self.db.db() as c:
                if turn := args.get("turn"):
                    return [
                        json.loads(r[0])
                        for r in c.execute(
                            "SELECT entry FROM tool_runs WHERE turn=? ORDER BY rowid", (turn,)
                        )
                    ]
                return [
                    {"turn": r[0], "date": r[1], "status": r[2], "details": json.loads(r[3])}
                    for r in c.execute(
                        "SELECT id,finished,status,summary FROM attention WHERE summary IS NOT NULL ORDER BY finished DESC LIMIT ? OFFSET ?",
                        (min(30, args.get("limit", 5)), args.get("offset", 0)),
                    )
                ]
        if name == "publish_file":
            path = args["path"]
            data = tools_files.load(self.home, path, 50 * 1024**2)
            filename = Path(args.get("name") or path).name
            if not filename.strip(". ") or any(ord(c) < 32 for c in filename):
                raise ValueError("Choose a file name.")
            item = snapshot(self.db, path, data, filename)
            self.files.append(item)
            return item
        if name == "shell":
            result = subprocess.run(
                ["/bin/bash", "-lc", args["command"]],
                cwd=self.workspace,
                check=False,
                capture_output=True,
                timeout=150,
            )
            return {
                "exit": result.returncode,
                "output": (result.stdout + result.stderr)[:32000].decode(errors="replace"),
            }
        return tools.execute(self.home, self.db, name, args)

    def call(self, name, args):
        entry = {"name": name, "time": stamp()}
        image = None
        tool_name = "unknown"
        try:
            current = setup.load(self.home)
            if not current["complete"] or self.background and not current["background"]:
                raise ValueError("Assistant work is paused.")
            if self.full and not current["background_full" if self.background else "chat_full"]:
                raise ValueError("Full access has been disabled.")
            if name not in {t["name"] for t in self.catalog(studio=True)}:
                raise ValueError("This tool is unavailable.")
            tool_name = name
            if not isinstance(args, dict):
                raise TypeError("Use named arguments.")
            if name == "inspect_file":
                value, image = inspect(self.home, **args)
            else:
                value = self.run(name, args)
            result = json.dumps(value, ensure_ascii=False, default=str)
            if len(result) > 64000:
                result = (
                    result[:64000] + "\n[Truncated. Narrow the search or request a smaller range.]"
                )
            ok = True
        except Exception as exc:  # noqa: BLE001 - return a redacted provider error to the model
            ok = False
            result = json.dumps(
                {
                    "error": str(exc)[:600]
                    if isinstance(exc, MailError) or type(exc) is ValueError
                    else type(exc).__name__,
                    "instruction": render("shared/tool-error.md"),
                }
            )
        entry.update(ok=ok)
        monitoring.event(
            "tool",
            tool=tool_name,
            success=ok,
            background=self.background,
        )
        if name in ("change_mail", "save_draft", "calendar_event", "contact_card", "write_page"):
            entry.update(arguments=args, result=result[:2000])
        self.log.append(entry)
        if name not in ("shell", "inspect_file"):
            entry = dict(entry, arguments=args, result=result[:12000])
        with self.db.db() as c:
            c.execute(
                "INSERT INTO tool_runs VALUES(?,?)", (self.turn, json.dumps(entry, default=str))
            )
        return result, image, ok
