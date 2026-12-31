"""Only use signed list headers. A model never supplies the unsubscribe URL."""

import re
from email import policy
from email.parser import BytesParser
from urllib.parse import urlsplit

import dkim
import httpx

from .mail import addresses, identifier
from .mail_drafts import raw_message
from .mailbox import MailError, apply_action, check_origin


def block_key(row):
    meta = row["meta"]
    return "blocked." + identifier(meta["account"], meta["address"].casefold())


def blocked(db, row):
    with db.db() as conn:
        return (
            conn.execute(
                "SELECT 1 FROM blocked_senders WHERE sender_id=?", (block_key(row),)
            ).fetchone()
            is not None
        )


def one_click(raw, hosts):
    letter = BytesParser(policy=policy.default).parsebytes(raw)
    if (
        any(
            len(letter.get_all(h, [])) != 1
            for h in ["List-Unsubscribe", "List-Unsubscribe-Post", "From"]
        )
        or str(letter["List-Unsubscribe-Post"]).strip().lower() != "list-unsubscribe=one-click"
    ):
        return None
    urls = re.findall(r"<(https://[^<>\s]+)>", str(letter["List-Unsubscribe"]))
    if len(urls) != 1:
        return None
    target = urlsplit(urls[0])
    if (
        target.netloc.lower() not in hosts
        or not target.hostname
        or target.username is not None
        or target.port is not None
        or target.fragment
        or target.hostname != target.netloc.lower()
    ):
        return None
    senders = addresses(letter, "From")
    if len(senders) != 1:
        return None
    domain = senders[0].split("@")[-1].lower()
    verifier = dkim.DKIM(raw, timeout=5)
    for i in range(min(5, len(letter.get_all("DKIM-Signature", [])))):
        if (
            verifier.verify(idx=i)
            and verifier.domain.decode("ascii").lower() == domain
            and {b"from", b"list-unsubscribe", b"list-unsubscribe-post"}
            <= set(verifier.include_headers)
        ):
            return urls[0]
    return None


def apply(db, client, cfg, row, action):
    meta = row["meta"]
    if (
        cfg.get("allow_changes") is not True
        or meta.get("outgoing")
        or not meta["address"]
        or (action != "unblock" and meta["folder"].upper() != "INBOX")
    ):
        raise MailError("This action requires an incoming message and mailbox change permission.")
    if action == "block":
        result = apply_action(client, cfg, row, "trash")
        with db.db() as conn:
            conn.execute("INSERT OR IGNORE INTO blocked_senders VALUES(?)", (block_key(row),))
        result["meta"]["blocked"] = True
        return result
    if action == "unblock":
        with db.db() as conn:
            conn.execute("DELETE FROM blocked_senders WHERE sender_id=?", (block_key(row),))
        row["meta"]["blocked"] = False
        return row
    if action != "unsubscribe":
        raise MailError("Unknown list action.")
    uid = check_origin(client, cfg, row)
    target = one_click(raw_message(client, uid), cfg.get("unsubscribe_hosts", []))
    if not target:
        raise MailError("No verified one-click unsubscribe on a permitted host.")
    response = httpx.post(
        target,
        data={"List-Unsubscribe": "One-Click"},
        follow_redirects=False,
        trust_env=False,
        timeout=15,
    )
    if response.status_code not in {200, 202, 204}:
        raise MailError("The list did not confirm the unsubscribe request.")
    meta["unsubscribeRequested"] = True
    return row
