"""Exercise command parsing with a disposable home and no live accounts or models."""

import subprocess
import sys
from fcntl import LOCK_EX, LOCK_NB, flock
from stat import S_IMODE
from unittest.mock import ANY, AsyncMock, Mock

import pytest
from typer.testing import CliRunner

from parallax import attention, audit, cli, discoveries, pair, sources


@pytest.fixture(autouse=True)
def home(tmp_path, monkeypatch):
    path = tmp_path / "bok"
    monkeypatch.setenv("PARALLAX_HOME", str(path))
    return path


def run(*args):
    return CliRunner().invoke(cli.app, list(args), prog_name="parallax")


def test_help_is_specific_and_does_not_create_a_home(home, monkeypatch):
    # Typer forces terminal styling on GitHub Actions, even with NO_COLOR.
    monkeypatch.setenv("TERM", "dumb")
    commands = ("init", "serve", "pair", "sync", "watch", "research", "attend", "audit")
    overview = run("--help")
    assert overview.exit_code == 0
    for command in commands:
        assert command in overview.output
        assert run(command, "-h").exit_code == 0
    help_text = run("audit", "--help").output
    assert "--days" in help_text and "--port" not in help_text
    assert "Codex" in help_text
    assert "gmail-sent" in run("watch", "--help").output
    assert "gmail-sent" not in run("sync", "--help").output
    assert not home.exists()


@pytest.mark.parametrize(
    "args",
    [
        ["serve", "--days", "3"],
        ["serve", "--port", "0"],
        ["serve", "--port", "65536"],
        ["serve", "--port", "abc"],
        ["audit", "--days", "0"],
        ["audit", "--days", "31"],
        ["attend", "--port", "9876"],
        ["init", "gmail"],
        ["watch"],
        ["watch", "unknown"],
        ["sync"],
        ["sync", "gmail-sent"],
        ["sync", "gmail", "--seconds", "30"],
        ["sync", "whatsapp", "--seconds", "0"],
        ["sync", "whatsapp", "--seconds", "86401"],
        ["research"],
        ["research", "--topic", "  "],
        ["research", "--topic", "x" * 301],
    ],
)
def test_bad_arguments_fail_before_opening_the_store(home, args):
    assert run(*args).exit_code == 2
    assert not home.exists()


def test_init_creates_one_private_key(home):
    def init():
        return subprocess.run(
            [sys.executable, "-m", "parallax.cli", "init"],
            check=False,
            capture_output=True,
            text=True,
            umask=0o022,
        )

    first = init()
    assert first.returncode == 0
    key = home / "access.token"
    secret = key.read_text()
    assert len(secret) >= 32 and secret not in first.stdout + first.stderr
    assert S_IMODE(home.stat().st_mode) == 0o700
    assert S_IMODE(key.stat().st_mode) == 0o600
    again = init()
    assert again.returncode == 1 and key.read_text() == secret


@pytest.mark.parametrize("args,port", [([], 18745), (["--port", "9000"], 9000)])
def test_serve_stays_local(home, monkeypatch, args, port):
    home.mkdir()
    (home / "access.token").write_text("x" * 40)
    start = Mock()
    monkeypatch.setattr("uvicorn.run", start)
    assert run("serve", *args).exit_code == 0
    start.assert_called_once_with(ANY, host="127.0.0.1", port=port, access_log=False)
    assert start.call_args.args[0].state.store.path.parent == home


def test_watch_preserves_service_sources_and_exit_codes(home, monkeypatch):
    watch = Mock()
    monkeypatch.setattr(sources, "watch", watch)
    for source in (
        "gmail",
        "icloud",
        "outlook",
        "gmail-sent",
        "icloud-sent",
        "outlook-sent",
        "telegram",
        "whatsapp",
        "calendar",
    ):
        assert run("watch", source).exit_code == 0
        watch.assert_called_with(home, source)
    watch.side_effect = SystemExit(78)
    assert run("watch", "gmail").exit_code == 78


def test_sync(home, monkeypatch):
    sync = Mock()
    monkeypatch.setattr(sources, "sync", sync)
    assert run("sync", "gmail").exit_code == 0
    sync.assert_called_once_with(home, "gmail", 30)
    assert run("sync", "whatsapp", "--seconds", "60").exit_code == 0
    sync.assert_called_with(home, "whatsapp", 60)


def test_pair(monkeypatch):
    start = Mock()
    monkeypatch.setattr(pair, "main", start)
    assert run("pair").exit_code == 0
    start.assert_called_once_with()


def test_public_topic(home, monkeypatch):
    research = AsyncMock(return_value=None)
    monkeypatch.setattr(discoveries, "research", research)
    result = run("research", "--topic", "Ocean currents")
    assert result.exit_code == 0 and "No new finding" in result.output
    db, topic = research.await_args.args
    assert db.path.parent == home and topic == "Ocean currents"


def test_audit_and_attend_have_independent_locks(home, monkeypatch):
    work = AsyncMock()
    review = AsyncMock(return_value=None)
    monkeypatch.setattr(attention, "work", work)
    monkeypatch.setattr(audit, "review", review)
    home.mkdir()
    with (home / ".attend.lock").open("a") as lock:
        flock(lock, LOCK_EX | LOCK_NB)
        assert run("attend").exit_code == 1
        work.assert_not_called()
        assert run("audit").exit_code == 0
        assert review.await_args.args[2] == 7
    with (home / ".audit.lock").open("a") as lock:
        flock(lock, LOCK_EX | LOCK_NB)
        assert run("audit").exit_code == 1
        review.assert_awaited_once()
        assert run("attend").exit_code == 0
        work.assert_awaited_once()
    review.side_effect = RuntimeError("private detail")
    result = run("audit", "--days", "30")
    assert result.exit_code == 1 and review.await_args.args[2] == 30
    assert "RuntimeError" in result.output and "private detail" not in result.output


def test_prompt_examples_are_offline_and_show_actual_roles(home):
    from typing import get_args

    for name in get_args(cli.PromptExample):
        result = run("prompt", name)
        assert result.exit_code == 0, result.exception
        assert "Never send messages" in result.output
        assert "{{" not in result.output and "{%" not in result.output
    assert not home.exists()
    first = run("prompt", "quote").output
    assert "first pick of the day" in first and "another quote" not in first
    instructions, data = first.split("Codex · turn input")
    assert "Tide pools" in data and "Tide pools" not in instructions
    assert "another quote" in run("prompt", "another").output
    studio = run("prompt", "studio-quote").output
    assert "Studio · user" in studio and "Live web search is unavailable" in studio
    assert "first pick of the day" not in studio
    chat = run("prompt", "chat").output
    assert "Call me Sam." in chat.split("Codex · turn input")[1]
    assert "phone screen" not in run("prompt", "book").output
    assert run("prompt", "missing").exit_code == 2
