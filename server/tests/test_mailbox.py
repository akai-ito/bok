import json
from email.message import EmailMessage

import pytest
from fastapi.testclient import TestClient

from parallax import mail_drafts as drafts
from parallax import mailbox as mail
from parallax.api import make_app
from parallax.store import Store


def letter():
    m = EmailMessage()
    m["From"] = "Mira <mira@example.org>"
    m["Reply-To"] = "events@example.org"
    m["To"] = "me@example.org, other@example.org"
    m["Cc"] = "Owner@example.org, OTHER@example.org, leo@example.org"
    m["Message-ID"] = "<parent@example.org>"
    m["References"] = "<first@example.org> <second@example.org>"
    m["Subject"] = "Workshop"
    m.set_content("Does seven work?")
    m.add_attachment(b"Meeting place", maintype="text", subtype="plain", filename="place.txt")
    return m


class Server:
    def __init__(self):
        self.folders = {
            "INBOX": {1: letter().as_bytes()},
            "Sent": {},
            "Drafts": {},
            "Archive": {},
            "Bin": {},
        }
        self.flags = set()
        self.validity = 21
        self.writes = []
        self.searches = []

    def login(self, *args):
        pass

    def shutdown(self):
        pass

    def list_folders(self):
        return [
            ((flag,), b"/", key)
            for key, flag in zip(
                self.folders, [b"", b"\\Sent", b"\\Drafts", b"\\Archive", b"\\Trash"], strict=True
            )
        ]

    def select_folder(self, name, readonly):
        self.folder = name
        self.readonly = readonly
        return {b"EXISTS": len(self.folders[name]), b"UIDVALIDITY": self.validity}

    def search(self, criteria, charset=None):
        self.searches.append(criteria)
        return list(self.folders[self.folder])

    def fetch(self, ids, fields):
        assert all("BODY" not in f or "PEEK" in f for f in fields)
        return {
            uid: {
                b"FLAGS": tuple(self.flags),
                b"BODY[]<0>": raw[: mail.PREVIEW],
                b"BODY[]": raw,
                b"RFC822.SIZE": len(raw),
            }
            for uid, raw in self.folders[self.folder].items()
            if uid in ids
        }

    def add_flags(self, ids, flags):
        assert not self.readonly
        self.writes.append("add")
        self.flags.update(flags)

    def remove_flags(self, ids, flags):
        assert not self.readonly
        self.writes.append("remove")
        self.flags.difference_update(flags)

    def has_capability(self, cap):
        return True

    def move(self, ids, dest):
        assert not self.readonly
        self.writes.append("move")
        self.folders[dest][1] = self.folders[self.folder].pop(ids[0])

    def append(self, folder, data, flags):
        assert flags == [b"\\Draft"] and folder == "Drafts"
        self.writes.append("append")
        self.folders[folder][1] = data


@pytest.fixture()
def account(tmp_path, monkeypatch):
    path = tmp_path / "gmail.json"
    path.write_text(
        json.dumps(
            {
                "address": "owner@example.org",
                "aliases": ["me@example.org"],
                "signatures": {"me@example.org": "Kind regards"},
                "allow_changes": True,
                "app_password": "example",
            }
        )
    )
    path.chmod(0o600)
    box = Server()
    monkeypatch.setattr(mail, "IMAPClient", lambda *a, **k: box)
    return mail.account(tmp_path, "gmail"), box


def test_cursor_scope_catchup_and_validity(tmp_path, account):
    cfg, box = account
    db = Store(tmp_path)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    assert mail.import_folder(db, box, cfg, "INBOX", False) == 1
    assert mail.import_folder(db, box, cfg, "INBOX", False) == 0
    assert box.searches[-1] == ["UID", "2:*"]
    for i in range(2, 84):
        box.folders["INBOX"][i] = letter().as_bytes()
    assert mail.import_folder(db, box, cfg, "INBOX", False) == 82
    assert mail.import_folder(db, box, cfg, "INBOX", False) == 0
    box.folders["Sent"][1] = letter().as_bytes()
    assert mail.import_folder(db, box, cfg, "Sent", True) == 1
    assert mail.import_folder(db, box, dict(cfg, key="second"), "Sent", True) == 1
    assert len(db.search("", "mail", 100, 0)) == 85
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 82
    box.validity += 1
    with pytest.raises(mail.MailError, match="identity"):
        mail.import_folder(db, box, cfg, "INBOX", False)
    assert not box.writes


def test_search_and_action_guards(account):
    cfg, box = account
    item = mail.matches(box, cfg, "INBOX", ["TEXT", "workshop"], 30)[0]
    assert box.searches == [["TEXT", "workshop"]]
    assert box.readonly and not box.writes
    with pytest.raises(mail.MailError):
        mail.apply_action(box, dict(cfg, allow_changes=False), item, "flag")
    with pytest.raises(mail.MailError):
        mail.apply_action(box, dict(cfg, key="other"), item, "trash")
    box.validity += 1
    with pytest.raises(mail.MailError):
        mail.apply_action(box, cfg, item, "trash")
    box.validity -= 1
    assert not box.writes
    for action in ["read", "flag", "unread"]:
        mail.apply_action(box, cfg, item, action)
    assert box.flags == {b"\\Flagged"}
    assert mail.apply_action(box, cfg, item, "trash")["meta"]["movedTo"] == "Bin"
    with pytest.raises(mail.MailError):
        mail.apply_action(box, cfg, item, "trash")
    assert box.writes.count("move") == 1


def test_reference_chain_only(account):
    cfg, box = account
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    child = letter()
    child.replace_header("Message-ID", "<child@example.org>")
    child.replace_header("References", "<parent@example.org>")
    box.folders["Sent"][1] = child.as_bytes()
    child.replace_header("Message-ID", "<unrelated@example.org>")
    child.replace_header("References", "<notparent@example.org>")
    box.folders["Archive"][1] = child.as_bytes()
    result = mail.conversation(box, cfg, row)
    assert {r["meta"]["messageID"] for r in result} == {"child@example.org", "parent@example.org"}
    assert not box.writes


def test_draft_verified_not_duplicated_or_sent(account):
    cfg, box = account
    draft = {"id": "draft", "body": "Yes."}
    msg = drafts.compose(cfg, letter(), draft, True, [2])
    assert str(msg["From"]) == "me@example.org"
    assert str(msg["To"]) == "events@example.org, other@example.org"
    assert str(msg["Cc"]) == "leo@example.org"
    assert msg["In-Reply-To"] == "<parent@example.org>"
    assert str(msg["References"]) == "<first@example.org> <second@example.org> <parent@example.org>"
    assert "Kind regards" in msg.get_body().get_content()
    assert next(msg.iter_attachments()).get_payload(decode=True) == b"Meeting place"
    for _ in range(2):
        assert drafts.save_verified(box, cfg, msg)["saved"]
    simple = drafts.compose(cfg, letter(), draft, False, [])
    assert simple["Cc"] is None and simple["To"] == "events@example.org"
    with pytest.raises(mail.MailError, match="verified"):
        drafts.save_verified(box, cfg, simple)
    assert box.writes == ["append"]


def test_short_message_with_large_attachment(tmp_path, account):
    _, box = account
    big = letter()
    big.add_attachment(b"x" * 300000, maintype="image", subtype="png", filename="large.png")
    box.folders["INBOX"][1] = big.as_bytes()
    key = "k" * 40
    with TestClient(make_app(tmp_path, key), headers={"Authorization": "Bearer " + key}) as c:
        preview = c.post("/v1/mail/search", json={"provider": "gmail", "folder": "INBOX"}).json()[0]
        assert preview["meta"]["truncated"] and not preview["meta"]["complete"]
        path = "/v1/mail/" + preview["id"] + "/full"
        result = c.post(path, json={}).json()
        assert result["meta"]["complete"] and not result["meta"]["truncated"]
        assert result["meta"]["files"][-1]["name"] == "large.png"
        assert result["id"] == preview["id"] and result["source"] == preview["source"]
        big.replace_header("Message-ID", "<different@example.org>")
        box.folders["INBOX"][1] = big.as_bytes()
        assert c.post(path, json={}).status_code == 409
        assert box.readonly and not box.writes


def test_review_requires_exact_preview(tmp_path, account):
    _, box = account
    key = "k" * 40
    app = make_app(tmp_path, key)
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as c:
        assert c.get("/v1/mail/accounts").json()[0]["id"] == "gmail"
        source = c.post(
            "/v1/mail/search", json={"provider": "gmail", "folder": "INBOX", "text": "Workshop"}
        ).json()[0]
        assert (
            c.post("/v1/mail/" + source["id"] + "/files/2", json={}).json()["text"]
            == "Meeting place"
        )
        draft = c.post(
            "/v1/notes/draft", json={"origin": source["id"], "title": "Re: Workshop", "body": "OK"}
        ).json()
        path = "/v1/mail/" + draft["id"] + "/reply"
        preview = c.post(path, json={"reply_all": True}).json()
        assert "confirmation" in preview
        assert (
            c.post(
                path, json={"reply_all": False, "confirmation": preview["confirmation"]}
            ).status_code
            == 409
        )
        assert not box.writes
        req = {"reply_all": True, "confirmation": preview["confirmation"]}
        assert c.post(path, json=req).json()["saved"]
        assert c.post(path, json=req).status_code == 409
        assert box.writes == ["append"]


def test_outlook_rotation_and_idling(tmp_path, monkeypatch):
    cfg = tmp_path / "outlook.json"
    cfg.write_text(
        json.dumps({"address": "user@example.org", "refresh_token": "sample", "client_id": "app"})
    )
    cfg.chmod(0o600)
    box = Server()
    calls = []

    class Response:
        status_code = 200

        def json(self):
            return {"access_token": "new", "refresh_token": "rotated", "expires_in": 3600}

    def token(url, **kwargs):
        calls.append(url)
        return Response()

    monkeypatch.setattr(mail.httpx, "post", token)
    monkeypatch.setattr(mail, "IMAPClient", lambda *a, **k: box)
    box.oauth2_login = lambda name, key: calls.append(key)
    box.idle = lambda: calls.append("idle")
    box.idle_done = lambda: calls.append("done")

    def stop(timeout):
        raise ConnectionError

    box.idle_check = stop
    with pytest.raises(ConnectionError):
        mail.monitor(tmp_path, Store(tmp_path), "outlook", True)
    assert mail.outlook_token(tmp_path, mail.account(tmp_path, "outlook")) == "new"
    assert calls == [mail.TOKEN_URL, "new", "idle", "done"]
    assert json.loads(cfg.read_text())["refresh_token"] == "rotated"


def test_block_unblock_account_scope(tmp_path, account):
    from parallax import subscriptions

    cfg, box = account
    db = Store(tmp_path)
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    subscriptions.apply(db, box, cfg, row, "block")
    assert subscriptions.blocked(db, row)
    assert not subscriptions.blocked(db, {"meta": dict(row["meta"], account="another")})
    subscriptions.apply(db, box, cfg, row, "unblock")
    assert not subscriptions.blocked(db, row)


def test_list_permission_and_signed_header_coverage(monkeypatch):
    from parallax import subscriptions as lists

    example = letter()
    example["List-Unsubscribe"] = "<https://lists.example.org/leave>"
    example["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click"
    allowed = ["lists.example.org"]
    assert lists.one_click(example.as_bytes(), allowed) is None
    example["DKIM-Signature"] = "fixture"

    class Proof:
        domain = b"example.org"
        include_headers = (b"from", b"list-unsubscribe")

        def verify(self, idx):
            return True

    monkeypatch.setattr(lists.dkim, "DKIM", lambda *a, **kw: Proof())
    assert lists.one_click(example.as_bytes(), allowed) is None
    Proof.include_headers += (b"list-unsubscribe-post",)
    assert lists.one_click(example.as_bytes(), []) is None
    assert lists.one_click(example.as_bytes(), allowed) == "https://lists.example.org/leave"
    example.replace_header("List-Unsubscribe", "<https://lists.example.org@elsewhere.example.org/>")
    assert lists.one_click(example.as_bytes(), allowed) is None


def test_triage_needs_consent_and_agreement(tmp_path, account):
    from parallax import attention

    cfg, box = account
    db = Store(tmp_path)
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    plan = attention.Proposal(
        action="flag", confirmed=True, evidence="seven", description="Review time"
    )
    answers = {
        "triage": {"choice": "flag", "confidence": 0.998},
        "importance": {"choice": "normal"},
    }
    assert attention.disposition(tmp_path, db, row, answers, plan) == "review"
    (tmp_path / "gmail.json").write_text(json.dumps(dict(cfg, auto_triage=True)))
    answers["triage"]["choice"] = "trash"
    assert attention.disposition(tmp_path, db, row, answers, plan) == "review"
    assert not box.writes
    answers["triage"]["choice"] = "flag"
    assert attention.disposition(tmp_path, db, row, answers, plan) == "applied"
    assert box.flags == {b"\\Flagged"}


def test_search_page_survives_changes_and_rejects_replaced_folder(account):
    cfg, box = account
    inbox = box.folders["INBOX"]
    for uid in range(2, 6):
        inbox[uid] = letter().as_bytes()
    page = mail.matches(box, cfg, "INBOX", ["ALL"], 2)
    assert [m["meta"]["mailUID"] for m in page] == [5, 4]
    inbox.pop(4)
    inbox.pop(5)
    inbox[6] = letter().as_bytes()
    earlier = mail.matches(box, cfg, "INBOX", ["ALL"], 2, page[-1])
    assert [m["meta"]["mailUID"] for m in earlier] == [3, 2]
    box.validity += 1
    with pytest.raises(mail.MailError, match="changed"):
        mail.matches(box, cfg, "INBOX", ["ALL"], 2, page[-1])


def test_named_recipients_and_thread_survive_edits(account):
    cfg, box = account
    original = letter()
    original.replace_header("Reply-To", '"Voss, Clara" <events@example.org>')
    original.replace_header("Cc", "Leo <leo@example.org>")
    for body in ("First", "Revised"):
        msg = drafts.compose(cfg, original, {"id": "draft", "body": body}, True, [])
        assert str(msg["To"]) == '"Voss, Clara" <events@example.org>, other@example.org'
        assert str(msg["Cc"]) == "Leo <leo@example.org>"
        assert str(msg["References"]).endswith("<second@example.org> <parent@example.org>")
    assert drafts.save_verified(box, cfg, msg)["saved"]


def test_restart_in_snapshot_never_enqueues_history(tmp_path, account, monkeypatch):
    cfg, box = account
    db = Store(tmp_path)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    box.folders["INBOX"] = {i: letter().as_bytes() for i in range(1, 61)}
    fetch = box.fetch

    def cut(ids, fields):
        if ids[0] > 20:
            raise ConnectionError
        return fetch(ids, fields)

    monkeypatch.setattr(box, "fetch", cut)
    with pytest.raises(ConnectionError):
        mail.import_folder(db, box, cfg, "INBOX", False)
    monkeypatch.setattr(box, "fetch", fetch)
    assert mail.import_folder(db, box, cfg, "INBOX", False) == 60
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 0


def test_draft_context_finds_children_ignores_unsent_and_preserves_pending(tmp_path, account):
    import base64

    from parallax import mail_routes

    cfg, box = account
    parent = letter()
    del parent["References"]
    box.folders["INBOX"][1] = parent.as_bytes()
    child = letter()
    child.replace_header("Message-ID", "<child@example.org>")
    child.replace_header("References", "<parent@example.org>")
    box.folders["Sent"][1] = child.as_bytes()
    child.replace_header("Message-ID", "<draft@example.org>")
    box.folders["Drafts"][2] = child.as_bytes()
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    history = mail_routes.draft_context(tmp_path, row)
    assert len(history) == 1 and history[0]["sent_by_me"]
    token = "w" * 40
    app = make_app(tmp_path, token)
    app.state.store.put([row])
    with TestClient(app, headers={"Authorization": "Bearer " + token}) as c:
        draft = c.post(
            "/v1/notes/draft", json={"origin": row["id"], "title": "Reply", "body": "Example"}
        ).json()
        assert (
            c.post("/v1/mail/" + row["id"] + "/action", json={"action": "archive"}).status_code
            == 409
        )
        path = "/v1/mail/" + draft["id"] + "/reply"
        req = {
            "reply_all": True,
            "uploads": [{"name": "extra.txt", "data": base64.b64encode(b"one").decode()}],
        }
        req["confirmation"] = c.post(path, json=req).json()["confirmation"]
        req["uploads"][0]["data"] = base64.b64encode(b"two").decode()
        assert c.post(path, json=req).status_code == 409
        del req["confirmation"]
        req["confirmation"] = c.post(path, json=req).json()["confirmation"]
        assert c.post(path, json=req).json()["saved"]
        assert b"extra.txt" in box.folders["Drafts"][1]


async def test_bad_pdf_isolated_and_auditable(tmp_path, account):
    from zoneinfo import ZoneInfo

    from parallax import attention, audit

    cfg, box = account
    db = Store(tmp_path)
    attention.recover(db)
    msg = letter()
    del msg["References"]
    msg.add_attachment(b"bad", maintype="application", subtype="pdf", filename="scan.pdf")
    box.folders["INBOX"][1] = msg.as_bytes()
    db.put(mail.matches(box, cfg, "INBOX", ["ALL"], 30), live=True)
    assert await attention.step(tmp_path, db, ZoneInfo("UTC"))
    assert next(audit.batches(db, 7))[0]["error"] == "UnreadableAttachment"
    assert not box.writes


def test_uidplus_never_expunge_unverified_or_other_messages(account, monkeypatch):
    from unittest.mock import Mock

    cfg, box = account
    item = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    box._imap = Mock()
    box.has_capability = lambda cap: cap == "UIDPLUS"
    box.copy = Mock(return_value=None)
    box.delete_messages = Mock()
    box.uid_expunge = Mock(side_effect=lambda ids: box.folders["INBOX"].pop(ids[0]))
    box._imap.response.side_effect = [
        ("COPYUID", [b"21 1 8"]),
        ("COPYUID", [None]),
        ("COPYUID", [None]),
        ("COPYUID", [b"21 1 9"]),
    ]
    with pytest.raises(mail.MailError, match="unverified"):
        mail.apply_action(box, cfg, item, "archive")
    box.delete_messages.assert_not_called()
    box.folders["Archive"][9] = box.folders["INBOX"][1]
    mail.apply_action(box, cfg, item, "archive")
    box.uid_expunge.assert_called_once_with([1])


async def test_removed_mail_does_not_stop_the_queue(tmp_path, account):
    from zoneinfo import ZoneInfo

    from parallax import attention

    cfg, box = account
    db = Store(tmp_path)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    box.select_folder("INBOX", True)
    row = mail.fetch_rows(box, cfg, "INBOX", box.validity, [1])[0]
    db.put([row], live=True)
    box.folders["INBOX"].clear()
    assert await attention.step(tmp_path, db, ZoneInfo("UTC"))
    with db.db() as conn:
        assert (
            json.loads(conn.execute("SELECT summary FROM attention").fetchone()[0])["error"]
            == "MissingMessage"
        )
    assert not box.writes


def test_draft_flag_in_watched_folder_is_never_queued(tmp_path, account):
    cfg, box = account
    db = Store(tmp_path)
    with db.db() as conn:
        conn.execute("INSERT INTO preferences VALUES('attention.start','now')")
    mail.import_folder(db, box, cfg, "Sent", True)
    box.flags.add(b"\\Draft")
    box.folders["Sent"][1] = letter().as_bytes()
    mail.import_folder(db, box, cfg, "Sent", True)
    assert not db.search("", "mail", 100, 0)
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 0
