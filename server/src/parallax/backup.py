"""Back up only committed notebook revisions and only to a verified private repo."""

import os
import re
import subprocess
from pathlib import Path

from . import setup
from .store import Store


def backup(home, repo):
    if not re.fullmatch(r"[\w-]+/[\w.-]+", repo):
        raise ValueError("Configure a private owner/repository.")
    root = home / "memory"
    if not (root / ".git").is_dir() or root.is_symlink():
        return

    def run(*args):
        return subprocess.run(
            args, cwd=root, check=True, capture_output=True, text=True, timeout=80
        ).stdout.strip()

    if not run("git", "branch", "--list"):
        return
    rev = run("git", "rev-parse", "--verify", "HEAD")
    marker = home / "backed-up"
    if marker.exists() and marker.read_text() == repo + " " + rev:
        return
    if (
        run(
            "gh",
            "repo",
            "view",
            "github.com/" + repo,
            "--json",
            "visibility",
            "--jq",
            ".visibility",
        )
        != "PRIVATE"
    ):
        raise PermissionError("Backup requires private repository visibility.")
    remote = "git@github.com:" + repo + ".git"
    if run("git", "ls-remote", "--get-url", remote) != remote:
        raise PermissionError("Unexpected Git URL rewrite.")
    run("git", "push", "--quiet", remote, rev + ":refs/heads/main")
    if run("git", "ls-remote", remote, "refs/heads/main").split()[0] != rev:
        raise ValueError("Could not verify the private backup.")
    marker.write_text(repo + " " + rev)
    Store(home).status("Memory backup", 1, "Private backup verified")


if __name__ == "__main__":
    home = Path(os.getenv("PARALLAX_HOME", "~/.local/share/parallax")).expanduser()
    try:
        if setup.load(home)["complete"]:
            backup(home, os.getenv("PARALLAX_MEMORY_REPO", ""))
    except Exception as exc:  # noqa: BLE001 - hide transport details
        Store(home).stopped("Memory backup", type(exc).__name__)
        raise SystemExit("Private backup failed · " + type(exc).__name__) from None
