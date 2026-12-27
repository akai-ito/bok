import argparse
import os
import secrets
from pathlib import Path


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="parallax")
    parser.add_argument("action", choices=("init", "serve", "pair", "sync", "watch"))
    parser.add_argument("source", nargs="?", choices=("icloud", "telegram", "whatsapp"))
    parser.add_argument("--port", type=int, default=18745)
    parser.add_argument("--seconds", type=int, default=30, help="WhatsApp delivery window")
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
    elif args.action == "pair":
        from .pair import main as pair

        pair()
    elif args.action in ("sync", "watch"):
        if not args.source:
            parser.error("Name the source to sync.")
        from .sources import sync, watch

        if args.action == "sync":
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
