"""A one-request user service. Only GitHub supplies code, never the caller."""

import fcntl
import json
import os
import re
import shutil
import socket
import sqlite3
import subprocess
import time
import traceback
import urllib.request
from datetime import datetime
from pathlib import Path

REPO = "akai-ito/bok"
REMOTE = f"https://github.com/{REPO}.git"
HOME = Path.home()
ROOT = HOME / ".local/share/bok-releases"
LIVE = HOME / "parallax"
DATA = HOME / ".local/share/parallax"
UNITS = HOME / ".config/systemd/user"
FILES = (
    "parallax.service",
    "parallax-attention.service",
    "parallax-source@.service",
    "parallax-memory.service",
    "parallax-memory.timer",
)
INPUTS = (
    "server/src",
    "server/pyproject.toml",
    "server/uv.lock",
    "server/visual-lab",
    *(f"deploy/{name}" for name in FILES),
)
SOURCES = {
    "calendar": "Calendar",
    "telegram": "Telegram",
    "whatsapp": "WhatsApp",
    "gmail": "Gmail Inbox",
    "icloud": "iCloud Inbox",
    "outlook": "Outlook Inbox",
    "gmail-sent": "Gmail Sent",
    "icloud-sent": "iCloud Sent",
    "outlook-sent": "Outlook Sent",
}


def run(*args, cwd=None, timeout=30):
    return subprocess.run(
        args,
        check=True,
        cwd=cwd,
        timeout=timeout,
        text=True,
        stdin=subprocess.DEVNULL,
        capture_output=True,
    ).stdout.strip()


def failure(error):
    # Paths, command arguments and exception messages can contain private values.
    frames = [
        f"{frame.name}@{frame.lineno}"
        for frame in traceback.extract_tb(error.__traceback__)
        if frame.filename == __file__
    ]
    print("Release failed", type(error).__name__, *frames, flush=True)


def require(ok):
    if not ok:
        raise ValueError("release check failed")


def request(conn):
    peer = json.loads(
        run("tailscale", "whois", "--json", conn.getpeername()[0], timeout=5)
    )
    require("tag:bok-deploy" in peer["Node"].get("Tags", []))
    conn.settimeout(5)
    with conn.makefile("rb") as stream:
        match = re.fullmatch(
            rb"([0-9a-f]{40}) ([1-9][0-9]{0,18}) ([1-9][0-9]{0,8})\n",
            stream.readline(72),
        )
    require(match)
    return tuple(part.decode() for part in match.groups())


def verify(sha, number, attempt):
    url = f"https://api.github.com/repos/{REPO}/actions/runs/{number}"
    with urllib.request.urlopen(f"{url}/attempts/{attempt}", timeout=15) as response:
        event = json.load(response)
    require(
        event["event"] == "push"
        and event["head_branch"] == "main"
        and event["head_sha"] == sha
        and event["path"] == ".github/workflows/checks.yml"
        and event["run_attempt"] == int(attempt)
        and event["status"] == "in_progress"
    )
    # A failed-job rerun can reuse both successful checks from an earlier attempt.
    # Require the current deploy job too so a cached older attempt cannot qualify.
    with urllib.request.urlopen(
        url + "/jobs?filter=latest&per_page=100", timeout=15
    ) as response:
        jobs = json.load(response)["jobs"]
    require(
        any(
            j["name"] == "deploy"
            and j["status"] == "in_progress"
            and j["run_attempt"] == int(attempt)
            and j["head_sha"] == sha
            for j in jobs
        )
    )
    passed = {
        job["name"]
        for job in jobs
        if job["head_sha"] == sha and job["conclusion"] == "success"
    }
    require({"service", "iphone"} <= passed)


def main_head():
    return run("git", "ls-remote", "--exit-code", REMOTE, "refs/heads/main").split()[0]


def inputs(path):
    return run("git", "ls-tree", "-r", "HEAD", "--", *INPUTS, cwd=path)


def clean(path):
    require(not run("git", "status", "--porcelain", cwd=path))
    require(run("git", "rev-parse", "HEAD", cwd=path) == path.name)


def stage(path):
    if not path.exists():
        run(
            "git", "clone", "-q", "--depth=1", "--branch=main", REMOTE, path, timeout=90
        )
    require(not path.is_symlink())
    clean(path)
    if LIVE.resolve().name != "legacy" and inputs(LIVE) == inputs(path):
        return False
    server = path / "server"
    run("uv", "sync", "--frozen", "--python", "3.12", cwd=server, timeout=120)
    run(
        "npm",
        "ci",
        "--ignore-scripts",
        "--no-audit",
        "--no-fund",
        cwd=server / "visual-lab",
        timeout=120,
    )
    run(".venv/bin/python", "-c", "import parallax.api, parallax.sources", cwd=server)
    clean(path)
    return True


def api(path):
    token = (DATA / "access.token").read_text().strip()
    req = urllib.request.Request(
        "http://127.0.0.1:18745/" + path, headers={"Authorization": "Bearer " + token}
    )
    with urllib.request.urlopen(req, timeout=5) as response:
        return response.read().decode()


def system(*args):
    return run("systemctl", "--user", *args, timeout=90)


def running():
    output = system(
        "list-units",
        "--type=service",
        "--all",
        "--plain",
        "--no-legend",
        "--no-pager",
        "parallax*",
    )
    return {
        parts[0]
        for line in output.splitlines()
        if (parts := line.split())[2:4] == ["active", "running"]
    }


def services():
    names = [
        name
        for name in running()
        if name in FILES[:2] or name.startswith("parallax-source@")
    ]
    require("parallax.service" in names)
    return sorted(names)


def database_idle():
    conn = sqlite3.connect((DATA / "bok.sqlite").as_uri() + "?mode=ro", uri=True)
    try:
        if conn.execute(
            "SELECT 1 FROM turns WHERE status='pending' LIMIT 1"
        ).fetchone():
            return False
        if conn.execute(
            "SELECT 1 FROM attention WHERE status IN ('pending','working') LIMIT 1"
        ).fetchone():
            return False
    finally:
        conn.close()
    return True


def idle():
    if (
        system("list-jobs", "--no-legend", "--no-pager")
        or "parallax-memory.service" in running()
    ):
        return False
    if run("ss", "-Htn", "state", "established", "( sport = :18745 )"):
        return False
    if not database_idle():
        return False
    if LIVE.resolve().name != "legacy":
        metrics = api("metrics")
        for counter in ("parallax_active_chats", "parallax_background_tasks"):
            if not re.search(rf"^{counter} 0(?:\.0)?$", metrics, re.MULTILINE):
                return False
    return True


def healthy(names, since):
    if not set(names) <= running():
        return False
    entries = {row["source"]: row for row in json.loads(api("v1/status"))["sources"]}
    for name in names:
        if name.startswith("parallax-source@"):
            key = name.split("@")[1].removesuffix(".service")
            row = entries.get(SOURCES[key])
            if not row or row["status"] not in {"Receiving", "Synced", "Read only"}:
                return False
            if datetime.fromisoformat(row["last"]).timestamp() < since:
                return False
    return True


def point(link, dest):
    tmp = link.with_suffix(".switch")
    tmp.unlink(missing_ok=True)
    tmp.symlink_to(dest)
    os.replace(tmp, link)


def activate(path, names):
    point(LIVE, path)
    for name in FILES:
        temp = UNITS / (name + ".new")
        temp.write_bytes((path / "deploy" / name).read_bytes())
        os.replace(temp, UNITS / name)
    system("daemon-reload")
    since = int(time.time())
    system("restart", *names)
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        try:
            if healthy(names, since):
                return
        except (OSError, TimeoutError):
            pass
        time.sleep(3)
    raise TimeoutError("sync")


def switch(path):
    previous = LIVE.resolve(strict=True)
    require(LIVE.is_symlink() and previous.parent == ROOT and path.parent == ROOT)
    for name in FILES:
        require(
            (UNITS / name).read_bytes() == (previous / "deploy" / name).read_bytes()
        )
    names = services()
    for _ in range(30):
        if idle():
            break
        time.sleep(3)
    else:
        return "busy"
    if path.name != main_head():
        return "superseded"
    require(names == services() and idle())
    print("Switching to", path.name, flush=True)
    try:
        activate(path, names)
    except Exception as error:  # noqa: BLE001 - any activation failure needs rollback
        failure(error)
        print("Restoring previous release", flush=True)
        activate(previous, names)
        return "rolled-back"
    point(ROOT / "previous", previous)
    return "deployed"


def prune():
    keep = {LIVE.resolve(), (ROOT / "previous").resolve()}
    for path in ROOT.iterdir():
        if (
            path in keep
            or path.is_symlink()
            or not re.fullmatch("[a-f0-9]{40}", path.name)
        ):
            continue
        try:
            clean(path)
        except (ValueError, subprocess.SubprocessError):
            continue
        shutil.rmtree(path)


def deploy(sha, number, attempt):
    verify(sha, number, attempt)
    if sha != main_head():
        return "superseded"
    current = LIVE.resolve(strict=True)
    require(LIVE.is_symlink() and current.parent == ROOT)
    if current.name != "legacy":
        clean(current)
    if current.name == sha:
        return "current"
    path = ROOT / sha
    print("Staging", sha, flush=True)
    if not stage(path):
        prune()
        return "unchanged"
    result = switch(path)
    if result == "deployed":
        prune()
    return result


def main():
    with socket.fromfd(0, socket.AF_INET, socket.SOCK_STREAM) as conn:
        try:
            args = request(conn)
            with (ROOT / ".lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                result = deploy(*args)
        except Exception as error:  # noqa: BLE001 - keep private output off the wire
            failure(error)
            result = "failed"
        print(result, flush=True)
        conn.sendall((result + "\n").encode())


if __name__ == "__main__":
    main()
