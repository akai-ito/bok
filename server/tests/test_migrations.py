"""The first Bok release starts clean. Old stores are archived, never opened in place."""

import sqlite3
from concurrent.futures import ThreadPoolExecutor

import pytest
from alembic.autogenerate import compare_metadata
from alembic.migration import MigrationContext
from alembic.script import ScriptDirectory
from alembic.util.exc import CommandError
from sqlalchemy import inspect

from parallax.database import connection, schema
from parallax.store import Store


def test_fresh_start_matches_the_declared_schema(tmp_path):
    db = Store(tmp_path)
    assert db.path == tmp_path / "bok.sqlite"
    assert db.path.stat().st_mode & 0o077 == 0
    with db.engine.connect() as conn:
        assert compare_metadata(MigrationContext.configure(conn), schema.metadata) == []
        tables = set(inspect(conn).get_table_names())
        assert tables == set(schema.metadata.tables) | {"alembic_version"}
        assert not tables.intersection({"preferences", "records", "usage", "response_times"})
    with db.db() as conn:
        assert conn.execute("PRAGMA foreign_keys").fetchone()[0] == 1
        assert conn.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
        assert not conn.execute("PRAGMA foreign_key_check").fetchall()
        assert conn.execute("PRAGMA integrity_check").fetchone()[0] == "ok"


def test_old_directory_cannot_silently_start_an_empty_service(tmp_path):
    old = tmp_path / "assistant.sqlite"
    old.write_bytes(b"untouched")
    with pytest.raises(RuntimeError, match="one-time import"):
        Store(tmp_path)
    assert old.read_bytes() == b"untouched" and not (tmp_path / "bok.sqlite").exists()


def test_failed_upgrade_rolls_back_ddl_and_data(tmp_path, monkeypatch):
    db = Store(tmp_path)
    db.chats.begin("first", "chat", "An existing question")

    def fail(config, target):
        connection = config.attributes["connection"]
        connection.exec_driver_sql("DELETE FROM chats")
        connection.exec_driver_sql("CREATE TABLE interrupted(id TEXT)")
        raise RuntimeError("injected failure")

    with monkeypatch.context() as patch:
        patch.setattr(connection.command, "upgrade", fail)
        with pytest.raises(RuntimeError, match="injected failure"):
            Store(tmp_path)
    reopened = Store(tmp_path)
    assert reopened.chats.existing("first")["question"] == "An existing question"
    assert not inspect(reopened.engine).has_table("interrupted")
    with db.db() as conn:
        conn.execute("UPDATE alembic_version SET version_num='future'")
    with pytest.raises(CommandError, match="future"):
        Store(tmp_path)


def test_workers_upgrade_once(tmp_path):
    head = ScriptDirectory.from_config(connection.configuration()).get_current_head()
    with ThreadPoolExecutor(max_workers=8) as pool:
        stores = list(pool.map(Store, [tmp_path] * 10))
    for store in stores:
        with store.db() as db:
            assert [row[0] for row in db.execute("SELECT version_num FROM alembic_version")] == [
                head
            ]


def test_deletion_and_bookmark_constraints(tmp_path):
    with Store(tmp_path).db() as conn:
        for columns, values in (
            ("turn_id", ("missing",)),
            ("turn_id,quote_id", ("one", "two")),
            ("snapshot", (None,)),
        ):
            with pytest.raises(sqlite3.IntegrityError):
                conn.execute(
                    f"INSERT INTO saved_items(id,saved_at,{columns}) VALUES('key','today',{','.join('?' for _ in values)})",
                    values,
                )
