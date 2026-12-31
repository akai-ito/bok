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
    # The retired rollups remain readable by the previous service on rollback.
    with store.db() as db:
        assert db.execute("SELECT count(*) FROM usage").fetchone()[0] == 2
        rows = db.execute("SELECT engine,calls,first,seconds FROM response_times").fetchall()
        assert [tuple(row) for row in rows] == [("studio", 2, 6, 9)]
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
    for store in stores:
        with store.db() as db:
            assert migrations.revision(db) == len(migrations.MIGRATIONS)
