import sqlite3
from concurrent.futures import ThreadPoolExecutor

import pytest

from parallax import migrations
from parallax.store import Store, stamp


def test_unversioned_database_keeps_history_and_pairs_only_known_durations(tmp_path):
    with sqlite3.connect(tmp_path / "assistant.sqlite") as db:
        db.executescript(migrations.INITIAL)
        db.execute("PRAGMA user_version=2")
        for engine, emitted in [("codex", 1), ("studio", 2)]:
            db.execute(
                "INSERT INTO usage VALUES(?,?,'success',2,9,6,?,0,0,0,0,0)",
                (stamp()[:10], engine, emitted),
            )
    store = Store(tmp_path)
    old, complete = store.totals()
    assert old["calls"] == 2 and old["timed_calls"] == 0 and old["first"] is None
    assert complete["first"] == 3 and complete["seconds"] == 4.5
    store.meter("codex", "success", 20, 16, {})
    store.meter("codex", "success", 1, None, {})
    data = Store(tmp_path).totals()[0]
    assert data["calls"] == 4 and data["timed_calls"] == 1
    assert data["first"] == 16 and data["seconds"] == 20 and data["all_seconds"] == 7.5
    with store.db() as db:
        assert migrations.revision(db) == len(migrations.MIGRATIONS)
        assert db.execute("pragma integrity_check").fetchone()[0] == "ok"


def test_broken_or_newer_revision_stops_without_partial_schema(tmp_path, monkeypatch):
    store = Store(tmp_path)
    version = len(migrations.MIGRATIONS)
    monkeypatch.setattr(
        migrations, "MIGRATIONS", (*migrations.MIGRATIONS, "CREATE TABLE partial(x); BAD SQL;")
    )
    with pytest.raises(sqlite3.OperationalError):
        Store(tmp_path)
    with store.db() as db:
        assert migrations.revision(db) == version
        assert not db.execute("select name from sqlite_master where name='partial'").fetchone()
        db.execute("INSERT INTO bok_schema VALUES(999)")
    with pytest.raises(RuntimeError, match="Unsupported"):
        Store(tmp_path)


def test_workers_upgrade_once(tmp_path):
    with sqlite3.connect(tmp_path / "assistant.sqlite") as db:
        db.executescript(migrations.INITIAL)
        db.execute("PRAGMA journal_mode=WAL")
    with ThreadPoolExecutor(max_workers=8) as pool:
        stores = list(pool.map(Store, [tmp_path] * 10))
    assert all(store.totals() == [] for store in stores)
