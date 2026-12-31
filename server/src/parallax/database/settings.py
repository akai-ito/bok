"""One typed record per owner setting group and sparse overrides per model task."""

from datetime import UTC, datetime
from pathlib import Path
from sqlite3 import Connection
from typing import Literal
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import BaseModel, ConfigDict, Field, field_validator
from sqlalchemy import JSON, CheckConstraint, Column, Table, Text

from . import connection
from .base import metadata

settings = Table(
    "settings",
    metadata,
    Column("key", Text, primary_key=True),
    Column("value", JSON, nullable=False),
    CheckConstraint("json_valid(value) AND json_type(value) = 'object'", name="valid_group"),
)
model_settings = Table(
    "model_settings",
    metadata,
    Column("task", Text, primary_key=True),
    Column("configuration", JSON, nullable=False),
    CheckConstraint(
        "json_valid(configuration) AND json_type(configuration) = 'object'",
        name="valid_configuration",
    ),
)


class Group(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)


class Personal(Group):
    timezone: str = "UTC"
    preferred_name: str = Field(default="", max_length=80)
    assistant_name: str = Field(default="", max_length=80)

    @field_validator("timezone")
    @classmethod
    def valid_timezone(cls, value: str) -> str:
        try:
            ZoneInfo(value)
        except (ZoneInfoNotFoundError, ValueError, OSError):
            raise ValueError("Choose a valid time zone.") from None
        return value

    @field_validator("preferred_name", "assistant_name")
    @classmethod
    def clean_name(cls, value: str) -> str:
        if not value.isprintable():
            raise ValueError("Choose a single-line name.")
        return value.strip()


class Access(Group):
    chat_full: bool = False
    background_full: bool = False


class Automation(Group):
    background: bool = False
    auto_calendar: bool = False
    auto_external: bool = False
    auto_contacts: bool = False
    attention_since: str | None = None
    receipts_since: str | None = None


class Learning(Group):
    history: Literal["all", "365", "90", "none"] = "all"


class Setup(Group):
    complete: bool = False
    calendar: str | None = None
    assistant_calendar: str | None = None
    addressbook: str | None = None
    worker_error: str | None = None


class OwnerSettings(Group):
    personal: Personal = Personal()
    access: Access = Access()
    automation: Automation = Automation()
    learning: Learning = Learning()
    setup: Setup = Setup()

    def snapshot(self) -> dict:
        """Expose editable owner values without internal activation timestamps."""
        groups = self.model_dump(exclude={"automation": {"attention_since", "receipts_since"}})
        return {key: value for group in groups.values() for key, value in group.items()}

    @classmethod
    def from_snapshot(cls, values: dict) -> "OwnerSettings":
        remaining = values.copy()
        groups = {}
        for name, field in cls.model_fields.items():
            groups[name] = {
                key: remaining.pop(key) for key in field.annotation.model_fields if key in remaining
            }
        if remaining:
            raise ValueError("Unknown setting.")
        return cls.model_validate(groups)


def load(home: Path) -> OwnerSettings:
    if not (home / "bok.sqlite").is_file():
        return OwnerSettings()
    with connection.read(home) as conn:
        groups = {}
        for name, raw in conn.execute("SELECT key, value FROM settings"):
            group = OwnerSettings.model_fields[name].annotation
            groups[name] = group.model_validate_json(raw)
        return OwnerSettings(**groups)


def _save_group(conn: Connection, key: str, group: Group) -> None:
    conn.execute(
        "INSERT INTO settings (key, value) VALUES (?, ?) "
        "ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        (key, group.model_dump_json()),
    )


def save(home: Path, values: dict) -> None:
    """The setup API never modifies receipt or attention activation times."""
    owner = OwnerSettings.from_snapshot(values)
    with connection.Database(home).db() as conn:
        conn.execute("BEGIN IMMEDIATE")
        current = _automation(conn)
        automation = owner.automation.model_copy(
            update={
                "attention_since": current.attention_since,
                "receipts_since": current.receipts_since,
            }
        )
        for key in OwnerSettings.model_fields:
            _save_group(conn, key, automation if key == "automation" else getattr(owner, key))


def _automation(conn: Connection) -> Automation:
    row = conn.execute("SELECT value FROM settings WHERE key = 'automation'").fetchone()
    return Automation.model_validate_json(row[0]) if row else Automation()


def attention_enabled(conn: Connection) -> str | None:
    return _automation(conn).attention_since


def receipt_since(conn: Connection) -> str | None:
    return _automation(conn).receipts_since


def _switch(conn: Connection, key: str, enabled: bool, since: str | None = None) -> None:
    if not conn.in_transaction:
        conn.execute("BEGIN IMMEDIATE")
    group = _automation(conn)
    if enabled != (getattr(group, key) is not None):
        timestamp = (since or datetime.now(UTC).isoformat()) if enabled else None
        _save_group(conn, "automation", group.model_copy(update={key: timestamp}))


def set_attention(conn: Connection, enabled: bool, *, since: str | None = None) -> None:
    _switch(conn, "attention_since", enabled, since)


def receipts(conn: Connection, enabled: bool | None = None) -> bool:
    if enabled is not None:
        _switch(conn, "receipts_since", enabled)
    return receipt_since(conn) is not None


def model_overrides(conn: Connection) -> dict[str, str]:
    return dict(conn.execute("SELECT task, configuration FROM model_settings"))


def save_model(conn: Connection, task: str, configuration: str | None) -> None:
    if configuration is None:
        conn.execute("DELETE FROM model_settings WHERE task = ?", (task,))
    else:
        conn.execute(
            "INSERT INTO model_settings (task, configuration) VALUES (?, ?) "
            "ON CONFLICT (task) DO UPDATE SET configuration = excluded.configuration",
            (task, configuration),
        )
