"""The setup API owns explicitly enabled user units. Reading setup never touches systemd."""

import os
import subprocess

from . import mailbox, setup_auth, tools_files
from .mail import identifier
from .store import stamp

ATTEND = "parallax-attention.service"


def watchers(provider):
    names = [provider]
    if provider in mailbox.HOSTS:
        names.append(provider + "-sent")
    if provider == "icloud":
        names.append("calendar")
    return [f"parallax-source@{name}.service" for name in names]


def sources(provider):
    if provider in mailbox.HOSTS:
        names = [mailbox.NAMES[provider] + suffix for suffix in [" Inbox", " Sent", " Mail"]]
        return names + (["Calendar"] if provider == "icloud" else [])
    return ["WhatsApp" if provider == "whatsapp" else "Telegram"]


class ServiceError(RuntimeError):
    """A safe message about a service operation."""


def manage(enable, units):
    if not units:
        return
    if os.environ.get("PARALLAX_MANAGE_WATCHERS") != "1":
        raise ServiceError("The server is not configured to manage background services.")
    try:
        subprocess.run(
            ["systemctl", "--user", "enable" if enable else "disable", "--now", *units],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=True,
            timeout=20,
        )
    except (OSError, subprocess.SubprocessError) as error:
        action = "start" if enable else "stop"
        raise ServiceError(
            f"Could not {action} the selected services. Check the server and retry."
        ) from error


def queue_changes(db, enabled):
    with db.db() as conn:
        if enabled:
            conn.execute(
                "INSERT OR IGNORE INTO preferences VALUES('attention.start',?)", (stamp(),)
            )
        else:
            conn.execute("DELETE FROM preferences WHERE key='attention.start'")
            conn.execute(
                "UPDATE attention SET status='paused', finished=? WHERE status='pending'",
                (stamp(),),
            )


def desired(settings, providers):
    if not settings["complete"]:
        return []
    units = [unit for p in providers for unit in watchers(p)]
    if settings["background"] or (providers and settings["history"] != "none"):
        units.append(ATTEND)
    return units


def apply(home, db, old, new, retry=False):
    """Only called after saving the owner's decision. Avoid restarting unrelated sources."""
    if not old and not new:
        return
    stopped = [unit for unit in old if unit not in new]
    started = [unit for unit in new if retry or unit not in old]
    manage(False, stopped)
    if "parallax-source@whatsapp.service" in started:
        setup_auth.load_history(home, db)
    if "parallax-source@telegram.service" in started:
        db.status("Telegram", 0, "Loading history")
    manage(True, started)


def forget_cache(db, provider, cfg):
    # A fresh account must not see old search results, live jobs or a previous UID watermark.
    # Drafts, saved records, chat history and memory are independent of the sync cache.
    with db.db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        conn.execute("DELETE FROM preferences WHERE key=?", ("history.start." + provider,))
        if provider == "whatsapp":
            conn.execute(
                "DELETE FROM preferences WHERE key IN ('whatsapp.history','whatsapp.last_pass') OR key GLOB 'whatsapp.cursor.*'"
            )
            conn.execute("DELETE FROM sync WHERE source='WhatsApp history'")
        if provider == "telegram":
            conn.execute("DELETE FROM preferences WHERE key GLOB 'telegram.history.*'")
        if provider in setup_auth.SESSIONS:
            conn.execute(
                "DELETE FROM preferences WHERE key GLOB ?", ("profile." + provider + ".*",)
            )
            files = conn.execute(
                """SELECT json_extract(meta,'$.media.path') FROM records
                WHERE source=? AND kind='message' AND json_extract(meta,'$.media.path') IS NOT NULL""",
                (sources(provider)[0],),
            ).fetchall()
            for (path,) in files:
                tools_files.remove_export(db.path.parent, path)
        for name in sources(provider):
            conn.execute("DELETE FROM sync WHERE source=?", (name,))
            conn.execute(
                """UPDATE attention SET status='disconnected',finished=?
                 WHERE status='pending' AND record IN (SELECT id FROM records WHERE source=?)""",
                (stamp(), name),
            )
            conn.execute(
                "DELETE FROM records WHERE source=? AND kind IN ('event','mail','message')", (name,)
            )
        if provider in mailbox.HOSTS:
            conn.execute(
                """DELETE FROM preferences WHERE key GLOB 'source.*' AND
                (json_extract(value,'$.meta.provider')=? OR
                 (?='icloud' AND json_extract(value,'$.kind') IN ('event','contact')))""",
                (provider, provider),
            )
            for folder in ["INBOX", *cfg.get("available_folders", [])]:
                key = "mail.cursor." + identifier(cfg["key"], folder)
                conn.execute("DELETE FROM preferences WHERE key=?", (key,))
