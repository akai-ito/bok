from datetime import UTC, datetime

from parallax.mail import envelope
from parallax.review import changes, eligible_ack
from parallax.store import Store


def request(body="Please confirm receipt of this email.", extra=""):
    return envelope(
        f"Subject: Request\nFrom: service@example.org\nTo: owner@example.org\nMessage-ID: <ack@example.org>\n{extra}\n{body}".encode(),
        "sample",
        datetime.now(UTC),
    )


def test_ambiguous_and_bulk():
    assert eligible_ack(request())
    assert not eligible_ack(request("Can you confirm the meeting tomorrow?"))
    assert not eligible_ack(request("Please confirm receipt.\nAlso reply yes to agree."))
    assert not eligible_ack(request(extra="List-Id: News\n"))
    assert not eligible_ack(request(extra="Cc: other@example.org\n"))
    assert not eligible_ack(request(extra="Reply-To: other@example.org\n"))


def test_repeat_after_dismissal(tmp_path):
    db = Store(tmp_path)
    old = request()
    db.put([old], replace_source="Calendar")
    assert not db.search("", "draft", 10, 0)
    db.receipts(True)
    db.put([old], replace_source="Calendar")
    assert not db.search("", "draft", 10, 0)
    incoming = request()
    db.put([incoming], replace_source="Calendar")
    db.put([incoming], replace_source="Calendar")
    results = db.search("", "draft", 10, 0)
    assert len(results) == 1
    db.delete(results[0]["id"])
    db.put([incoming], replace_source="Calendar")
    assert not db.search("", "draft", 10, 0)


def test_tentative_move_and_confirmation():
    old = {"date": "2031-03-06", "meta": {"occurrence": "test", "status": "tentative"}}
    new = {"date": "2031-03-08", "meta": {"occurrence": "test", "status": "confirmed"}}
    changes([old], [new])
    assert "Moved from" in new["meta"]["change"]
    assert "Now confirmed" in new["meta"]["change"]
    after = {"date": new["date"], "meta": {"occurrence": "test", "status": "confirmed"}}
    changes([new], [after])
    assert after["meta"] == new["meta"]
    future = {"date": "2031-03-20", "meta": {"occurrence": "test", "status": "confirmed"}}
    changes([old, old], [future])
    assert "change" not in future["meta"]
