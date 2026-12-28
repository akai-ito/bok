"""A private Git notebook. Onboarding can import an independently prepared directory."""

import fcntl
import hashlib
import os
import re
import subprocess
import tempfile
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path

from fastapi import HTTPException
from pydantic import BaseModel, Field


class Page(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    revision: str | None = None
    body: str = Field(max_length=1_500_000)


class Selection(BaseModel):
    ids: list[str]


def key(path):
    return hashlib.sha256(str(path).encode()).hexdigest()[:32]


def paths(root):
    if not root.is_dir() or root.is_symlink():
        return {}
    return {
        key(p.relative_to(root)): p.relative_to(root)
        for p in sorted(root.rglob("*.md"))
        if not any(s.startswith(".") for s in p.relative_to(root).parts)
        and p.is_file()
        and p.resolve().is_relative_to(root.resolve())
        and not p.is_symlink()
    }


def parse(path, *, with_revision=False):
    text = path.read_text()
    revision = {"revision": key(text)} if with_revision else {}
    title = path.stem.replace("-", " ").capitalize()
    if text.startswith("# "):
        heading, _, text = text.partition("\n")
        title = heading[2:].strip() or title
        text = text.removeprefix("\n")
    return {"title": title, "body": text, **revision}


def details(root, p):
    return {
        "folder": p.parts[0] if len(p.parts) > 1 else "",
        "date": datetime.fromtimestamp((root / p).stat().st_mtime, UTC).isoformat(),
    }


def listing(root, query=""):
    for i, p in paths(root).items():
        page = parse(root / p)
        body = page["body"]
        index = body.casefold().find(query.casefold())
        if (
            query
            and index < 0
            and query.casefold() not in str(p).casefold() + " " + page["title"].casefold()
        ):
            continue
        start = max(0, index - 150)
        yield {
            "id": i,
            "title": page["title"],
            "preview": body[start : start + 500],
            **details(root, p),
        }


@contextmanager
def locked(home):
    root = home / "memory"
    root.mkdir(mode=0o700, exist_ok=True)
    with (home / "memory.lock").open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield root


def save(root, changes):
    if not changes:
        return

    def git(*args):
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Bok",
                "-c",
                "user.email=bok@localhost",
                "-c",
                "commit.gpgsign=false",
                *args,
            ],
            cwd=root,
            check=True,
            capture_output=True,
        )

    if not (root / ".git").exists():
        git("init", "-q")
    for rel, text in changes.items():
        file = root / rel
        if rel.is_absolute() or not file.resolve().is_relative_to(root.resolve()):
            raise ValueError("Invalid notebook path.")
        file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile("w", dir=file.parent, delete=False) as f:
            f.write(text)
        os.replace(f.name, file)
    git("add", "--", *changes)
    if (
        subprocess.run(["git", "diff", "--cached", "--quiet"], cwd=root, check=False).returncode
        == 1
    ):
        git("commit", "-qm", "Update notebook", "--", *changes)


def edit(home, title, body, id=None, revision=None):
    page = Page(title=title, body=body)
    with locked(home) as root:
        rel = (
            paths(root).get(id)
            if id
            else Path("notes")
            / (
                (re.sub("[^a-z0-9]+", "-", title.lower()).strip("-")[:60] or "note")
                + "-"
                + key(title)[:8]
                + ".md"
            )
        )
        if id and not rel:
            raise ValueError("Page not found.")
        file = root / rel
        if file.exists() and (not id or (revision and key(file.read_text()) != revision)):
            raise ValueError("Page exists or changed. Read again before rewriting.")
        if rel in (Path("profile.md"), Path("voice.md")) and len(body) > (
            6000 if rel.stem == "profile" else 3000
        ):
            raise ValueError("Shorten this preference or create a separate page.")
        save(root, {rel: "# " + " ".join(page.title.splitlines()) + "\n\n" + body})
        return key(rel)


def read(home, id):
    root = home / "memory"
    index = paths(root)
    rel = index.get(id)
    if not rel:
        raise ValueError("Page not found.")
    page = parse(root / rel, with_revision=True)
    links = {}
    for dest in set(re.findall(r"\]\(memory:([\w./-]+)\)", page["body"])):
        file = Path(dest if dest.endswith(".md") else dest + ".md")
        target = key(file)
        if index.get(target) == file and target != id:
            links[dest] = target
    return dict(page, **details(root, rel), **({"links": links} if links else {}))


def install(app, home):
    archive = home / "import"
    current = home / "memory"

    @app.get("/v1/memory")
    def available():
        existing = paths(current)
        return [
            dict(page, selected=page["id"] not in existing, imported=page["id"] in existing)
            for page in listing(archive)
        ]

    @app.put("/v1/memory")
    def import_pages(selection: Selection):
        with locked(home) as root:
            candidates = paths(archive)
            if any(i not in candidates for i in selection.ids):
                raise HTTPException(404, "Import has changed. Refresh the list.")
            existing = paths(root)
            changes = {
                candidates[i]: (archive / candidates[i]).read_text()
                for i in selection.ids
                if i not in existing
            }
            save(root, changes)
            return {"count": len(changes)}

    @app.get("/v1/memory/pages")
    def pages(q: str = ""):
        return list(listing(current, q.strip()))

    @app.get("/v1/memory/pages/{id}")
    def details(id: str):
        try:
            return read(home, id)
        except ValueError as exc:
            raise HTTPException(404, str(exc)) from None

    @app.put("/v1/memory/pages/{id}")
    def change(id: str, page: Page):
        try:
            edit(home, page.title, page.body, id, page.revision)
            return read(home, id)
        except ValueError as exc:
            raise HTTPException(409, str(exc)) from None
