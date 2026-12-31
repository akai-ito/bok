"""Bok's terminal commands. Load each service only when its command runs."""

import asyncio
import os
import secrets
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import Annotated, Literal, get_args

import typer

app = typer.Typer(
    help="Manage the Bok server and connected accounts.",
    epilog="Try 'parallax serve --help' or 'parallax watch --help' for command options.",
    no_args_is_help=True,
    pretty_exceptions_enable=False,
    context_settings={"help_option_names": ["-h", "--help"]},
)

# A one-off mail sync reads both folders. Each watcher follows just one.
SyncSource = Literal["icloud", "gmail", "outlook", "calendar", "telegram", "whatsapp"]
WatchSource = Literal[SyncSource, "icloud-sent", "gmail-sent", "outlook-sent"]


def _home() -> Path:
    home = Path(os.getenv("PARALLAX_HOME", "~/.local/share/parallax")).expanduser()
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    return home


PromptExample = Literal[
    "quote", "another", "studio-quote", "title", "chat", "book", "mail", "voice"
]


@app.command()
def prompt(
    example: Annotated[
        PromptExample, typer.Argument(show_choices=False, help=", ".join(get_args(PromptExample)))
    ],
) -> None:
    """Preview Bok's instructions and fictional input offline. No model or account is used."""
    from parallax.prompts.preview import preview

    print(preview(example))


@app.command()
def init() -> None:
    """Create a private access key once in the Bok data directory."""
    key = _home() / "access.token"
    try:
        with key.open("x") as f:
            f.write(secrets.token_urlsafe(36))
    except FileExistsError:
        raise SystemExit("An access key already exists. Kept the existing key.") from None
    print(f"Access key created at {key}")


@app.command()
def serve(
    port: Annotated[int, typer.Option(ge=1, le=65535, help="Local API port.")] = 18745,
) -> None:
    """Run the private API on 127.0.0.1."""
    import uvicorn

    from .api import make_app

    home = _home()
    try:
        key = (home / "access.token").read_text().strip()
    except FileNotFoundError:
        raise SystemExit("No access key. Check PARALLAX_HOME or run 'parallax init'.") from None
    uvicorn.run(make_app(home, key), host="127.0.0.1", port=port, access_log=False)


@app.command()
def pair() -> None:
    """Start interactive account pairing on this machine."""
    from . import pair

    pair.main()


@app.command()
def sync(
    source: Annotated[
        SyncSource, typer.Argument(show_choices=False, help=", ".join(get_args(SyncSource)))
    ],
    seconds: Annotated[
        int | None,
        typer.Option(ge=1, le=86400, help="WhatsApp delivery window in seconds (default 30)."),
    ] = None,
) -> None:
    """Refresh a source once. Mail includes both Inbox and Sent.

    For a one-minute delivery window, run 'parallax sync whatsapp --seconds 60'.
    """
    if seconds is not None and source != "whatsapp":
        raise typer.BadParameter("Only used with 'sync whatsapp'.", param_hint="--seconds")
    from . import sources

    sources.sync(_home(), source, seconds if seconds is not None else 30)


@app.command()
def watch(
    source: Annotated[
        WatchSource, typer.Argument(show_choices=False, help=", ".join(get_args(WatchSource)))
    ],
) -> None:
    """Monitor one source continuously.

    Run 'parallax watch gmail' for Inbox or 'parallax watch gmail-sent' for Sent.
    """
    from . import sources

    sources.watch(_home(), source)


@app.command()
def research(
    topic: Annotated[str, typer.Option(help="Public topic to research for Discoveries.")],
) -> None:
    """Research a public topic and save a new finding if available."""
    from pydantic import ValidationError

    from . import discoveries
    from .store import Store

    try:
        brief = discoveries.Brief(topic=topic.strip())
    except ValidationError:
        raise typer.BadParameter("Use 2 to 300 characters.", param_hint="--topic") from None
    row = asyncio.run(discoveries.research(Store(_home()), brief.topic))
    print("Added one finding." if row else "No new finding.")


@contextmanager
def _exclusive(home: Path, command: str) -> Iterator[None]:
    """Run at most one instance of each job and keep provider errors out of logs."""
    from fcntl import LOCK_EX, LOCK_NB, flock

    with (home / f".{command}.lock").open("a") as lock:
        try:
            flock(lock, LOCK_EX | LOCK_NB)
        except BlockingIOError:
            raise SystemExit(f"{command} is already running.") from None
        try:
            yield
        except Exception as exc:  # noqa: BLE001 - hide private content
            raise SystemExit(f"{command} stopped · {type(exc).__name__}") from None


@app.command()
def attend() -> None:
    """Run background reviews and scheduled assistant tasks."""
    from parallax.models import metrics

    from .attention import work
    from .store import Store

    home = _home()
    with _exclusive(home, "attend"):
        metrics.start_worker()
        asyncio.run(work(home, Store(home)))


@app.command()
def audit(
    days: Annotated[int, typer.Option(ge=1, le=30, help="Days of decisions to review.")] = 7,
) -> None:
    """Send eligible background records to hosted Codex for a private audit."""
    from .audit import review
    from .store import Store

    home = _home()
    with _exclusive(home, "audit"):
        path = asyncio.run(review(home, Store(home), days))
        print(path or "No eligible decisions. No model called.")


def main() -> None:
    os.umask(0o077)
    app(prog_name="parallax")


if __name__ == "__main__":
    main()
