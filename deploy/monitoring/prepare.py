"""Initialize the private Linux monitoring directory, never the Git checkout."""

import json
import os
import re
import secrets
import subprocess
from pathlib import Path


def prepare():
    os.umask(0o077)
    root = Path(__file__).resolve().parent
    if root != Path.home() / ".local/share/bok-monitoring":
        raise SystemExit("Run from the installed monitoring directory.")
    status = json.loads(subprocess.check_output(["tailscale", "status", "--json"]))
    node = status["Self"]
    host = node["DNSName"].rstrip(".")
    login = status["User"][str(node["UserID"])]["LoginName"]
    if not re.fullmatch(r"[a-z0-9.-]+[.]ts[.]net", host) or not re.fullmatch(
        r"[\w.+@-]+", login
    ):
        raise SystemExit("Review Tailscale identity before provisioning.")
    config = root / ".env"
    values = f"BOK_HOST={host}\nBOK_LOGIN={login}\nBOK_UID={os.getuid()}\nBOK_GID={os.getgid()}\n"
    if config.exists() and config.read_text() != values:
        raise SystemExit("Identity changed. Review the Grafana login before updating.")
    if not config.exists():
        config.write_text(values)
    for name in ("data/prometheus", "data/grafana", "dashboards"):
        (root / name).mkdir(parents=True, exist_ok=True)
    # Only the dedicated bind mount is visible to the unprivileged textfile collector.
    # Traversing the enclosing host directory still requires the service account.
    root.chmod(0o700)
    textfile = root / "textfile"
    textfile.mkdir(exist_ok=True)
    textfile.chmod(0o755)
    secret = Path.home() / ".local/share/parallax/metrics.token"
    for file in (secret, root / "admin.secret"):
        if not file.exists():
            with file.open("x") as f:
                f.write(secrets.token_urlsafe(48))
    # Never give the collector the application bearer key or private data directory.
    if not (root / "metrics.token").exists():
        os.link(secret, root / "metrics.token")
    if not secret.samefile(root / "metrics.token"):
        raise SystemExit("Review mismatched metrics keys.")


if __name__ == "__main__":
    prepare()
