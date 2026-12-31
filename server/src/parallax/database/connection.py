"""Open private SQLite connections and upgrade the schema once, before serving requests."""

import sqlite3
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from alembic import command
from alembic.config import Config
from sqlalchemy import URL, create_engine, event
from sqlalchemy.pool import NullPool

MIGRATIONS = Path(__file__).resolve().parents[1] / "migrations"
# Alembic uses a module-level EnvironmentContext. SQLite serializes separate workers.
_upgrade_lock = threading.Lock()


def configuration() -> Config:
    config = Config()
    config.set_main_option("script_location", str(MIGRATIONS).replace("%", "%%"))
    return config


def engine_for(path: Path):
    engine = create_engine(
        URL.create("sqlite", database=str(path)), poolclass=NullPool, connect_args={"timeout": 10}
    )

    @event.listens_for(engine, "connect")
    def configure(db, _):
        db.execute("PRAGMA foreign_keys = ON")
        db.row_factory = sqlite3.Row

    return engine


def initialize(engine) -> None:
    with _upgrade_lock, engine.connect() as connection:
        connection.exec_driver_sql("PRAGMA journal_mode = WAL")
        connection.exec_driver_sql("BEGIN IMMEDIATE")
        config = configuration()
        config.attributes["connection"] = connection
        command.upgrade(config, "head")
        connection.commit()


class Database:
    def __init__(self, home: Path):
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = home / "bok.sqlite"
        if (home / "assistant.sqlite").exists():
            raise RuntimeError(
                "Archive the old installation and verify the one-time import before starting Bok."
            )
        if not self.path.exists():
            self.path.touch(mode=0o600, exist_ok=True)
        self.engine = engine_for(self.path)
        initialize(self.engine)

    @contextmanager
    def db(self) -> Iterator[sqlite3.Connection]:
        """One unit of work. Keep SQLite's parameter binding, row names and transaction semantics."""
        handle = self.engine.raw_connection()
        try:
            with handle.driver_connection as connection:
                yield connection
        finally:
            handle.close()


@contextmanager
def read(home: Path) -> Iterator[sqlite3.Connection]:
    """Read already initialized settings, including while a worker owns the writer lock."""
    path = (home / "bok.sqlite").resolve()
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=10)
    try:
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA query_only=ON")
        yield db
    finally:
        db.close()
