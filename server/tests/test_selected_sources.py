from threading import Barrier

import pytest

from parallax import tools
from parallax.mailbox import MailError
from parallax.steps import activity
from parallax.store import Store


def test_selected_sources_share_a_page_and_do_not_touch_mail(tmp_path, monkeypatch):
    db = Store(tmp_path)
    sources = ["memory", "calendar"]
    args = {"source": sources, "query": "harbour"}
    schema = tools.catalog()[0]["parameters"]["properties"]["source"]
    assert {choice["type"] for choice in schema["anyOf"]} == {"string", "array"}
    assert activity("search_sources", args)["detail"] == "memory + calendar · harbour"
    barrier = Barrier(2, timeout=3)

    def match(kind):
        def find(_cfg, query, start, end):
            assert query == "harbour"
            barrier.wait()
            return [
                {
                    "id": kind,
                    "kind": kind,
                    "source": kind,
                    "title": query,
                    "date": "2030",
                    "body": "",
                    "meta": {},
                }
            ]

        return find

    monkeypatch.setattr(tools.mailbox, "configured", lambda _: ["icloud"])
    monkeypatch.setattr(tools.mailbox, "account", lambda *_: {})
    monkeypatch.setattr(tools.tools_mail, "scan", lambda *_: pytest.fail("mail requested"))
    monkeypatch.setattr(tools, "notebook", match("memory"))
    monkeypatch.setattr(tools, "event_rows", match("event"))
    result = tools.execute(tmp_path, db, "search_sources", args)
    assert not result["errors"]
    assert {item["id"] for item in result["items"]} == {"memory", "event"}
    assert result["next_offset"] is None


@pytest.mark.parametrize(
    "args",
    [
        {"source": []},
        {"source": ["memory", "invalid"]},
        {"source": ["memory", "all"]},
        {"source": ["mail", "calendar"], "provider": "icloud"},
    ],
)
def test_invalid_scopes_never_broaden_the_search(args, tmp_path):
    with pytest.raises(MailError):
        tools.execute(tmp_path, Store(tmp_path), "search_sources", args)
