import json
from datetime import UTC, datetime
from email.message import EmailMessage
from ssl import SSLEOFError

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
                b"INTERNALDATE": datetime.now(UTC),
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
        from parallax.database.settings import set_attention

        set_attention(conn, True, since="2022-01-01T00:00:00+00:00")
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


def test_short_message_with_large_attachment(tmp_path, account, onboarded):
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


def test_review_requires_exact_preview(tmp_path, account, onboarded):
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


def test_triage_permissions_and_composable_actions(tmp_path, account):
    from parallax import tools

    cfg, box = account
    db = Store(tmp_path)
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    db.put([row])
    args = {"id": row["id"], "read": True, "flagged": True, "destination": "archive"}
    path = tmp_path / "gmail.json"
    path.write_text(json.dumps(dict(cfg, allow_changes=False)))
    with pytest.raises(mail.MailError, match="disabled"):
        tools.execute(tmp_path, db, "change_mail", args)
    path.write_text(json.dumps(cfg))
    with pytest.raises(mail.MailError, match="existing folder"):
        tools.execute(tmp_path, db, "change_mail", args | {"destination": "Wrong"})
    with pytest.raises(mail.MailError, match="Blocking"):
        tools.execute(tmp_path, db, "change_mail", args | {"sender_action": "block"})
    assert box.writes == []
    result = tools.execute(tmp_path, db, "change_mail", args)
    assert result["seen"] and result["flagged"] and result["movedTo"] == "Archive"
    assert box.writes == ["add", "add", "move"]
    assert not box.folders["INBOX"]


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
        from parallax.database.settings import set_attention

        set_attention(conn, True, since="2022-01-01T00:00:00+00:00")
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


def test_draft_context_finds_children_ignores_unsent_and_preserves_pending(
    tmp_path, account, onboarded
):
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


def test_bad_pdf_isolated_and_original_still_available(tmp_path, account):
    from parallax import tools, tools_files

    cfg, box = account
    db = Store(tmp_path)
    msg = letter()
    msg.add_attachment(b"bad", maintype="application", subtype="pdf", filename="scan.pdf")
    box.folders["INBOX"][1] = msg.as_bytes()
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    db.put([row])
    data = tools.execute(tmp_path, db, "open_item", {"id": row["id"], "part": 3})
    assert data["preview_error"] and tools_files.load(tmp_path, data["path"], 10) == b"bad"
    assert "seven" in tools.execute(tmp_path, db, "open_item", {"id": row["id"]})["body"]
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
        from parallax.database.settings import set_attention

        set_attention(conn, True, since="2022-01-01T00:00:00+00:00")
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
        from parallax.database.settings import set_attention

        set_attention(conn, True, since="2022-01-01T00:00:00+00:00")
    mail.import_folder(db, box, cfg, "Sent", True)
    box.flags.add(b"\\Draft")
    box.folders["Sent"][1] = letter().as_bytes()
    mail.import_folder(db, box, cfg, "Sent", True)
    assert not db.search("", "mail", 100, 0)
    with db.db() as conn:
        assert conn.execute("SELECT count(*) FROM attention").fetchone()[0] == 0


def test_outlook_estimated_size_does_not_destroy_a_complete_message(account, monkeypatch):
    cfg, box = account
    cfg["provider"] = "outlook"
    box.select_folder("INBOX", True)
    fetch = box.fetch

    def estimate(ids, fields):
        data = fetch(ids, fields)
        for item in data.values():
            item[b"RFC822.SIZE"] = 46 * 1024 * 1024
            item.pop(b"BODY[]")
        return data

    monkeypatch.setattr(box, "fetch", estimate)
    item = mail.fetch_rows(box, cfg, "INBOX", box.validity, [1])[0]
    assert not item["meta"]["truncated"] and item["meta"]["complete"]
    assert drafts.raw_message(box, 1) == box.folders["INBOX"][1]
    monkeypatch.setattr(box, "fetch", lambda *_: {1: {b"BODY[]<0>": b"x" * (30 * 1024 * 1024 + 1)}})
    with pytest.raises(drafts.Oversized):
        drafts.raw_message(box, 1)


def test_repeat_history_skips_known_bodies_and_duplicate_labels(tmp_path, account, monkeypatch):
    from parallax import learning, tools

    _, box = account
    db = Store(tmp_path)
    # Identical mail under two labels. An item without a Message-ID is still
    # identified by its own scoped UID on later passes.
    known = letter()
    known["Date"] = "Fri, 03 Jan 2020 10:02:00 +0000"
    box.folders["INBOX"][1] = box.folders["Archive"][9] = known.as_bytes()
    anonymous = letter()
    anonymous["Date"] = "Fri, 03 Jan 2020 10:00:00 +0000"
    del anonymous["Message-ID"]
    box.folders["INBOX"][2] = anonymous.as_bytes()
    initial = list(tools.mail_history(tmp_path, "gmail", None))
    assert len(initial) == 2
    with db.db() as c:
        c.executemany("INSERT INTO learned VALUES('gmail',?)", [(r["id"],) for r in initial])

    fetched = []
    fetch = box.fetch

    def record(ids, fields):
        if "BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)]" in fields:
            return {
                i: {
                    b"BODY[HEADER.FIELDS (MESSAGE-ID)]": box.folders[box.folder][i].split(
                        b"\n\n", 1
                    )[0],
                    b"FLAGS": (),
                }
                for i in ids
            }
        fetched.extend((box.folder, i) for i in ids)
        return fetch(ids, fields)

    monkeypatch.setattr(box, "fetch", record)
    assert not list(learning.batches(tmp_path, db, "gmail", None))
    assert not fetched
    fresh = letter()
    fresh["Date"] = "Fri, 03 Jan 2020 10:01:00 +0000"
    fresh.replace_header("Message-ID", "<second@example.org>")
    box.folders["INBOX"][3] = fresh.as_bytes()
    box.folders["Archive"][10] = fresh.as_bytes()
    assert len(next(learning.batches(tmp_path, db, "gmail", None))) == 1
    assert fetched == [("INBOX", 3)]
    # A reused UID in a new folder generation is not the old message.
    box.validity += 1
    assert len(next(learning.batches(tmp_path, db, "gmail", None))) == 3
    assert not box.writes and box.readonly

    monkeypatch.setattr(box, "fetch", lambda *_: {})
    with pytest.raises(mail.MissingMessage):
        list(learning.batches(tmp_path, db, "gmail", None))


def test_live_search_links_and_drafts_without_sending_or_mirroring(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    follow = letter()
    follow.replace_header("Message-ID", "<follow@example.org>")
    follow.replace_header("References", "<parent@example.org>")
    box.folders["Sent"][2] = follow.as_bytes()
    follow.replace_header("Message-ID", "<draft@example.org>")
    box.folders["Drafts"][3] = follow.as_bytes()
    results = tools.execute(tmp_path, db, "search_sources", {"query": "Workshop", "source": "mail"})
    assert not results["errors"]
    assert {r["folder"] for r in results["items"]} == {"INBOX", "Sent"}
    assert ["TEXT", "Workshop", "UNDRAFT"] in box.searches
    assert not db.search("", "mail", 30, 0)
    key = next(r["id"] for r in results["items"] if not r["outgoing"])
    thread = tools.execute(tmp_path, db, "open_item", {"id": key, "thread": True})
    assert {r["folder"] for r in thread["items"]} == {"INBOX", "Sent"}
    rows = list(tools.mail_history(tmp_path, "gmail", None))
    assert len(rows) == 2 and not box.writes
    data = tools.execute(tmp_path, db, "open_item", {"id": key, "part": 2})
    assert data["text"] == "Meeting place"
    args = {
        "provider": "gmail",
        "reply_to": key,
        "reply_all": True,
        "body": "Yes.",
        "files": [data["path"]],
    }
    for _ in range(2):
        result = tools.execute(tmp_path, db, "save_draft", args)
        assert result["saved"] and not result["sent"]
        assert result["sender"] == "me@example.org" and result["cc"] == "leo@example.org"
    assert box.writes == ["append"]
    assert b"Kind regards" in box.folders["Drafts"][1]
    assert data["name"].encode() in box.folders["Drafts"][1]
    assert tools.library_item(tmp_path, db, key)["meta"]["mailUID"] == 1
    assert len(db.search("", "mail", 30, 0)) == 1
    box.folders["INBOX"].clear()
    with pytest.raises(mail.MissingMessage):
        tools.library_item(tmp_path, db, key)
    assert len(tools.library_search(tmp_path, db, "Workshop", "mail", 30, 0)) == 1


def test_new_draft_configured_alias_only(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    args = {
        "provider": "gmail",
        "to": ["friend@example.org"],
        "subject": "Details",
        "body": "Tomorrow.",
        "sender": "me@example.org",
    }
    with pytest.raises(mail.MailError, match="alias"):
        tools.execute(tmp_path, db, "save_draft", args | {"sender": "stranger@example.org"})
    with pytest.raises(mail.MailError):
        tools.execute(tmp_path, db, "save_draft", args | {"files": ["../gmail.json"]})
    assert tools.execute(tmp_path, db, "save_draft", args)["saved"]
    assert b"Kind regards" in box.folders["Drafts"][1]
    assert b"In-Reply-To" not in box.folders["Drafts"][1]
    assert box.writes == ["append"]


def test_unflag_and_pending_reply_before_move(tmp_path, account):
    from parallax import tools

    cfg, box = account
    db = Store(tmp_path)
    row = mail.matches(box, cfg, "INBOX", ["ALL"], 30)[0]
    db.put([row, {**row, "id": "waiting", "kind": "draft", "meta": {"origin": row["id"]}}])
    args = {"id": row["id"], "flagged": False, "read": True}
    with pytest.raises(mail.MailError, match="pending reply"):
        tools.execute(tmp_path, db, "change_mail", args | {"destination": "trash"})
    assert not box.writes
    box.flags.add(b"\\Flagged")
    result = tools.execute(tmp_path, db, "change_mail", args)
    assert not result["flagged"] and result["seen"]


def test_idle_protocol_disconnect_reselects_but_bad_login_stops(tmp_path, account, monkeypatch):
    from imapclient.exceptions import IMAPClientError, LoginError

    _, box = account
    box.idle = lambda: None
    box.idle_done = lambda: None

    def disconnected(timeout):
        raise IMAPClientError("idle closed")

    box.idle_check = disconnected
    with pytest.raises(ConnectionError):
        mail.monitor(tmp_path, Store(tmp_path), "gmail", False)

    def login(*args):
        raise LoginError("rejected")

    monkeypatch.setattr(box, "login", login)
    with pytest.raises(LoginError):
        mail.watch_folder(tmp_path, Store(tmp_path), "gmail", False)


def test_watch_reconnects_after_tls_eof(tmp_path, monkeypatch):
    from imapclient.exceptions import LoginError

    attempts = iter((SSLEOFError("connection closed"), LoginError("rejected")))
    waits = []

    def monitor(*args):
        raise next(attempts)

    monkeypatch.setattr(mail, "monitor", monitor)
    monkeypatch.setattr(mail.time, "sleep", waits.append)
    with pytest.raises(LoginError):
        mail.watch_folder(tmp_path, Store(tmp_path), "outlook", False)
    assert waits == [1]


def test_long_body_exact_text_and_paged_context(tmp_path, account, onboarded):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    body = "Long body\n" * 2300 + "An important postscript"
    msg = EmailMessage()
    msg["From"] = "friend@example.org"
    msg["To"] = "owner@example.org"
    msg["Subject"] = "Planning"
    msg["Message-ID"] = "<project@example.org>"
    msg.set_content(body)
    box.folders["INBOX"][1] = msg.as_bytes()
    row = tools.library_search(tmp_path, db, "Planning", "mail", 10, 0)[0]
    assert row["meta"]["truncated"] and not row["meta"]["complete"]
    full = tools.library_item(tmp_path, db, row["id"])
    assert full["meta"]["complete"] and not full["meta"]["truncated"]
    assert full["body"].endswith("An important postscript")
    token = "x" * 42
    with TestClient(
        make_app(tmp_path, token), headers={"Authorization": "Bearer " + token}
    ) as client:
        loaded = client.post("/v1/mail/" + row["id"] + "/full", json={}).json()
        assert loaded["meta"]["complete"] and loaded["body"] == full["body"]
    part = tools.open_item(tmp_path, db, row["id"])
    assert part["next_offset"] == 16000
    assert tools.open_item(tmp_path, db, row["id"], offset=16000)["body"].endswith(
        "An important postscript"
    )


def test_search_hit_works_in_mail_routes_without_cached_row(tmp_path, account, onboarded):
    from parallax import tools

    _, box = account
    token = "s" * 42
    app = make_app(tmp_path, token)
    db = app.state.store
    row = tools.library_search(tmp_path, db, "Workshop", "mail", 10, 0)[0]
    assert db.get(row["id"]) is None
    with TestClient(app, headers={"Authorization": "Bearer " + token}) as c:
        r = c.post("/v1/mail/" + row["id"] + "/files", json={})
        assert r.status_code == 200 and r.json()[0]["part"] == 2
    assert db.get(row["id"])["title"] == "Workshop" and not box.writes


def test_unflagged_drafts_search_only_when_explicit_and_never_in_history(tmp_path, account):
    from parallax import tools

    _, box = account
    box.folders["Drafts"][1] = box.folders["INBOX"].pop(1)
    db = Store(tmp_path)
    assert tools.search(tmp_path, db, "Workshop", "mail")["items"] == []
    row = tools.search(tmp_path, db, "Workshop", "mail", folder="Drafts")["items"][0]
    assert row["isDraft"]
    assert not list(tools.mail_history(tmp_path, "gmail", None))
    with pytest.raises(mail.MailError, match="unsent draft"):
        tools.execute(
            tmp_path, db, "save_draft", {"provider": "gmail", "body": "Okay", "reply_to": row["id"]}
        )
    assert not box.writes


def test_historical_mail_moved_back_to_inbox_is_not_new(tmp_path, account, monkeypatch):
    cfg, box = account
    db = Store(tmp_path)
    from parallax import setup_workers

    setup_workers.queue_changes(db, True)
    mail.import_folder(db, box, cfg, "INBOX", False)
    original = box.fetch

    def fetch(ids, fields):
        data = original(ids, fields)
        for props in data.values():
            props[b"INTERNALDATE"] = datetime(2004, 1, 2, tzinfo=UTC)
        return data

    monkeypatch.setattr(box, "fetch", fetch)
    box.folders["INBOX"][2] = letter().as_bytes()
    mail.import_folder(db, box, cfg, "INBOX", False)
    with db.db() as c:
        assert c.execute("SELECT count(*) FROM attention").fetchone()[0] == 0


def test_native_mail_reader_is_passive_and_previews_are_transient(tmp_path, account, onboarded):
    import base64
    import io

    from PIL import Image

    _, box = account
    msg = letter()
    msg.clear_content()
    msg.set_content("Text version")
    msg.add_alternative(
        """<html><head><title>Hidden</title></head><body>
        <h1>Invitation</h1><p>View <a href="https://example.org/date">schedule</a></p>
        <img src="cid:poster%40example.org" alt="Poster">
        <img src="https://tracker.example.org/pixel">
        <blockquote><p>Previous message</p></blockquote>
        <script>secret()</script><a href="javascript:bad()">Unsafe</a>
        <a href="https://password@example.org/">Credentials</a>
        </body></html>""",
        subtype="html",
    )
    data = io.BytesIO()
    Image.new("RGB", (1000, 100), "blue").save(data, format="PNG")
    msg.get_payload()[1].add_related(
        data.getvalue(), maintype="image", subtype="png", cid="<poster@example.org>"
    )
    box.folders["INBOX"][1] = msg.as_bytes()
    key = "k" * 40
    with TestClient(make_app(tmp_path, key), headers={"Authorization": "Bearer " + key}) as c:
        row = c.post("/v1/mail/search", json={"provider": "gmail", "folder": "INBOX"}).json()[0]
        assert row["meta"]["hasHTML"] and "mailBlocks" not in row["meta"]
        loaded = c.post(f"/v1/mail/{row['id']}/full", json={}).json()
        assert loaded["body"].endswith("Text version")
        blocks = loaded["meta"]["mailBlocks"]
        assert blocks[0]["heading"] and blocks[0]["runs"][0]["text"] == "Invitation"
        assert blocks[1]["runs"][1] == {"text": "schedule", "link": "https://example.org/date"}
        assert blocks[2]["alt"] == "Poster"
        assert Image.open(io.BytesIO(base64.b64decode(blocks[2]["image"]))).size == (900, 90)
        assert blocks[3]["quoted"]
        for hidden in ("Hidden", "secret", "javascript", "password", "tracker"):
            assert hidden not in str(blocks)
        assert "mailBlocks" not in Store(tmp_path).get(row["id"])["meta"]
        assert box.readonly and not box.writes


def test_native_mail_reader_rejects_broken_images_and_unsafe_links():
    from parallax.mail_reading import blocks, web_link

    msg = EmailMessage()
    msg.set_content('<img src="cid:test" alt="A map"><p>Next</p>', subtype="html")
    msg.add_related(b"bad", maintype="image", subtype="png", cid="<test>")
    assert blocks(msg)[0]["runs"][0]["text"] == "A map"
    for value in ("file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "https://["):
        assert web_link(value) is None


def test_recent_follows_filed_mail_and_never_includes_trash_or_drafts(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    for folder, day in [("INBOX", 1), ("Archive", 3), ("Drafts", 4), ("Bin", 5), ("Sent", 2)]:
        message = letter()
        message.replace_header("Subject", folder)
        message.replace_header("Message-ID", f"<{folder}@example.org>")
        message["Date"] = datetime(2026, 1, day, tzinfo=UTC)
        box.folders[folder][1] = message.as_bytes()
    rows = tools.library_search(tmp_path, db, "", "mail", 2, 0)
    assert [row["title"] for row in rows] == ["Archive", "Sent"]
    assert rows[0]["meta"]["folder"] == "Archive"
    assert [row["title"] for row in tools.library_search(tmp_path, db, "", "mail", 2, 2)] == [
        "INBOX"
    ]
    assert not box.writes and box.readonly


def test_discovery_reopens_filed_original_without_redirecting_mutations(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    source = tools.library_search(tmp_path, db, "", "mail", 12, 0)[0]
    db.put([source])
    tools.execute(tmp_path, db, "change_mail", {"id": source["id"], "destination": "archive"})
    assert db.get(source["id"])["meta"]["movedTo"] == "Archive"
    row = tools.library_item(tmp_path, db, source["id"])
    assert row["id"] != source["id"] and row["meta"]["folder"] == "Archive"
    assert row["meta"]["messageID"] == source["meta"]["messageID"]
    assert box.readonly
    with pytest.raises(mail.MissingMessage):
        tools.execute(tmp_path, db, "change_mail", {"id": source["id"], "read": True})
    assert box.writes == ["move"]


def test_discovery_rejects_wrong_or_ambiguous_copies(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    source = tools.library_search(tmp_path, db, "", "mail", 12, 0)[0]
    box.folders["INBOX"].clear()
    wrong = letter()
    wrong.replace_header("Message-ID", "<other-parent@example.org>")
    box.folders["Archive"][1] = wrong.as_bytes()
    box.folders["Drafts"][2] = letter().as_bytes()
    with pytest.raises(mail.MissingMessage):
        tools.library_item(tmp_path, db, source["id"])
    box.folders["Archive"].update({2: letter().as_bytes(), 3: letter().as_bytes()})
    with pytest.raises(mail.MailError, match="Multiple copies"):
        tools.library_item(tmp_path, db, source["id"])
    assert not box.writes and box.readonly


def test_account_drafts_live_paginated_and_distinct_from_reviews(tmp_path, account, onboarded):
    _, box = account
    box.folders["Drafts"] = {i: letter().as_bytes() for i in range(1, 32)}
    key = "k" * 40
    app = make_app(tmp_path, key)
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as c:
        body = {"provider": "gmail", "folder": None}
        first = c.post("/v1/mail/search", json=body).json()
        assert len(first) == 30 and all(row["meta"]["isDraft"] for row in first)
        assert all(row["meta"]["folder"] == "Drafts" for row in first)
        second = c.post("/v1/mail/search", json=body | {"before": first[-1]["id"]}).json()
        assert [row["meta"]["mailUID"] for row in second] == [1]
        detail = c.post("/v1/mail/" + second[0]["id"] + "/full", json={}).json()
        assert detail["meta"]["isDraft"]
        box.folders["Drafts"].clear()
        assert c.post("/v1/mail/search", json=body).json() == []
        assert not Store(tmp_path).search("", "draft", 30, 0)
        assert not box.writes and box.readonly


@pytest.mark.parametrize(
    ("body", "rich", "plain"),
    [
        (
            (
                "Here is **one** *two* ~~three~~ `four` 😀\n\n> Quoted\n\n"
                "- [x] Done\n- [ ] Pending\n\nVisit [Example](https://example.org/)"
            ),
            [
                "<strong>one</strong>",
                "<em>two</em>",
                "<s>three</s>",
                "<code>four</code>",
                "<blockquote>",
                "<li>☑ Done</li>",
                'href="https://example.org/"',
            ],
            [
                "one two three four 😀",
                "> Quoted",
                "☑ Done",
                "☐ Pending",
                "Example (https://example.org/)",
            ],
        ),
        (
            (
                '<html><head><title>Hidden</title></head><body><p onclick="run()">'
                "<b>Bold</b> <s>gone</s> <i>italic</i></p><ol><li>First</li><li>Second</li></ol>"
                '<script>unsafe()</script><a href="javascript:bad()">Text</a></body></html>'
            ),
            ["<b>Bold</b>", "<s>gone</s>", "<i>italic</i>", "<ol>", "<li>Second</li>"],
            ["Bold gone italic", "1. First", "2. Second"],
        ),
    ],
)
def test_tool_drafts_use_real_mime_alternatives(tmp_path, account, body, rich, plain):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    args = {"provider": "gmail", "to": ["reader@example.org"], "subject": "Note", "body": body}
    for _ in range(2):
        result = tools.execute(tmp_path, db, "save_draft", args)
        assert result["saved"] and not result["sent"] and result["files"] == []
    assert box.writes == ["append"]
    msg = drafts.parse_message(box.folders["Drafts"][1])[0]
    assert msg.get_content_type() == "multipart/alternative"
    text = msg.get_body(("plain",)).get_content()
    html = msg.get_body(("html",)).get_content()
    assert all(value in html for value in rich)
    assert all(value in text for value in plain)
    assert all(
        value not in html + text
        for value in ["**", "~~", "onclick", "unsafe()", "javascript:", "Hidden"]
    )
    assert "<html>" not in text
    before = drafts.fingerprint(msg)
    msg.get_body(("html",)).set_content("<p>Other</p>", subtype="html")
    assert drafts.fingerprint(msg) != before


def test_tool_reply_keeps_quote_signature_and_attachment_in_place(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    original = letter()
    original.get_body().set_content("Read <b>this literally</b>")
    box.folders["INBOX"][1] = original.as_bytes()
    source = tools.library_search(tmp_path, db, "", "mail", 12, 0)[0]
    result = tools.execute(
        tmp_path,
        db,
        "save_draft",
        {
            "provider": "gmail",
            "reply_to": source["id"],
            "body": "**Yes**.",
            "parts": [2],
        },
    )
    assert result["files"] == ["place.txt"]
    msg = drafts.parse_message(box.folders["Drafts"][1])[0]
    assert msg.get_content_type() == "multipart/mixed"
    assert msg["In-Reply-To"] == "<parent@example.org>"
    assert next(msg.iter_attachments()).get_payload(decode=True) == b"Meeting place"
    text = msg.get_body(("plain",)).get_content()
    html = msg.get_body(("html",)).get_content()
    assert "Yes." in text and "> Read <b>this literally</b>" in text
    assert "<strong>Yes</strong>" in html and "&lt;b&gt;this literally&lt;/b&gt;" in html
    assert html.count("Kind regards") == text.count("Kind regards") == 1


def test_tool_draft_does_not_embed_remote_image_or_hidden_only_content(tmp_path, account):
    from parallax import tools

    _, box = account
    db = Store(tmp_path)
    for body in ["<script>secret()</script>", "![Icon](https://example.org/icon.png)"]:
        with pytest.raises(mail.MailError):
            tools.execute(
                tmp_path,
                db,
                "save_draft",
                {
                    "provider": "gmail",
                    "to": ["reader@example.org"],
                    "subject": "Note",
                    "body": body,
                },
            )
    assert not box.writes
