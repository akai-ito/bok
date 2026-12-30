"""Original bytes are available as relative paths inside Bok's workspace."""

import mimetypes
import os
import re
import stat
import uuid
from pathlib import Path

from .mailbox import MailError

CHAT_FILE_MIB = 100


def workspace(home):
    root = home / "workspace"
    root.mkdir(mode=0o700, exist_ok=True)
    return os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)


def load(home, name, limit):
    path = Path(name)
    if path.is_absolute() or not path.name or ".." in path.parts or any(ord(c) < 32 for c in name):
        raise MailError("Choose a workspace-relative file.")
    directory = workspace(home)
    try:
        for component in path.parts[:-1]:
            child = os.open(
                component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory
            )
            os.close(directory)
            directory = child
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise MailError("Choose a regular, unlinked workspace file.")
            data = stream.read(limit + 1)
            if len(data) > limit:
                raise MailError("Workspace files exceed the attachment size limit.")
            return data
    except OSError:
        raise MailError("Cannot read this workspace file.") from None
    finally:
        os.close(directory)


def export(home, data, name, mime):
    # Never use paths from a MIME header. Keep the real extension for readers.
    filename = re.sub(r"[^\w .()-]", "_", Path(name or "attachment").name)[-100:].strip(". ")
    filename = filename or "attachment"
    if not Path(filename).suffix:
        filename += mimetypes.guess_extension(mime) or ""
    folder = uuid.uuid4().hex
    directory = workspace(home)
    try:
        os.mkdir(folder, mode=0o700, dir_fd=directory)
        child = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
        try:
            fd = os.open(filename, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=child)
            with os.fdopen(fd, "wb") as stream:
                stream.write(data)
        finally:
            os.close(child)
    finally:
        os.close(directory)
    return {"path": folder + "/" + filename, "name": filename, "mime": mime, "bytes": len(data)}


def remove_export(home, path):
    """Disconnect cleanup only touches that message's exact exported file."""
    if not re.fullmatch(r"[0-9a-f]{32}/[^/]+", path):
        return
    folder, filename = path.split("/")
    if filename in (".", ".."):
        return
    directory = workspace(home)
    try:
        child = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
        try:
            os.unlink(filename, dir_fd=child)
            empty = not os.listdir(child)
        finally:
            os.close(child)
        if empty:
            os.rmdir(folder, dir_fd=directory)
    except FileNotFoundError:
        pass
    finally:
        os.close(directory)
