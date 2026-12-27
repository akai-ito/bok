import argparse
import os
import secrets
from pathlib import Path


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="parallax")
    parser.add_argument(
        "action", choices=("init", "serve", "pair", "sync", "watch", "research", "attend", "audit")
    )
    parser.add_argument(
        "source",
        nargs="?",
        choices=(
            "icloud",
            "icloud-sent",
            "gmail",
            "gmail-sent",
            "outlook",
            "outlook-sent",
            "calendar",
            "telegram",
            "whatsapp",
        ),
    )
    parser.add_argument("--port", type=int, default=18745)
    parser.add_argument("--seconds", type=int, default=30, help="WhatsApp delivery window")
    parser.add_argument("--topic", help="Public topic to research")
    parser.add_argument("--days", type=int, default=7)
    args = parser.parse_args()
    if not 1 <= args.seconds <= 86400:
        parser.error("Use a delivery window between 1 and 86400 seconds.")
    home = Path(os.getenv("PARALLAX_HOME", "~/.local/share/parallax")).expanduser()
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    key = home / "access.token"
    if args.action == "init":
        with key.open("x") as f:
            f.write(secrets.token_urlsafe(36))
        print(f"Access key created at {key}")
    elif args.action in ("attend", "audit"):
        import asyncio
        from fcntl import LOCK_EX, LOCK_NB, flock

        from .attention import work
        from .audit import review
        from .store import Store

        if not 1 <= args.days <= 30:
            parser.error("Choose 1 to 30 days.")
        with (home / ("." + args.action + ".lock")).open("a") as lock:
            flock(lock, LOCK_EX | LOCK_NB)
            db = Store(home)
            try:
                if args.action == "attend":
                    asyncio.run(work(home, db))
                else:
                    path = asyncio.run(review(home, db, args.days))
                    print(path or "No eligible decisions. No model called.")
            except Exception as exc:  # noqa: BLE001 - hide private content
                raise SystemExit(f"{args.action} stopped · {type(exc).__name__}") from None
    elif args.action == "research":
        import asyncio

        from .discoveries import Brief, research
        from .store import Store

        if not args.topic:
            parser.error("Provide a public topic with --topic.")
        row = asyncio.run(research(Store(home), Brief(topic=args.topic).topic))
        print("Added one finding." if row else "No new finding.")
    elif args.action == "pair":
        from .pair import main as pair

        pair()
    elif args.action in ("sync", "watch"):
        if not args.source:
            parser.error("Name the source to sync.")
        from .sources import sync, watch

        if args.action == "sync":
            if args.source.endswith("-sent"):
                parser.error("Use the provider name to refresh both folders.")
            sync(home, args.source, args.seconds)
        else:
            watch(home, args.source)
    else:
        import uvicorn

        from .api import make_app

        uvicorn.run(
            make_app(home, key.read_text().strip()),
            host="127.0.0.1",
            port=args.port,
            access_log=False,
        )


if __name__ == "__main__":
    main()
