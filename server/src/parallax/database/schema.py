"""The durable schema. Only domain tables own data. Search combines read-only projections."""

from sqlalchemy import (
    JSON,
    Boolean,
    CheckConstraint,
    Column,
    Computed,
    Date,
    Float,
    ForeignKey,
    Index,
    Integer,
    LargeBinary,
    Table,
    Text,
)

from . import files, settings
from .base import metadata

__all__ = ["files", "metadata", "settings"]


def key(name="id"):
    return Column(name, Text, primary_key=True)


def text(name):
    return Column(name, Text, nullable=False)


def document(name):
    return Column(
        name, JSON, CheckConstraint(f"json_valid({name})", name=f"valid_{name}"), nullable=False
    )


def flag(name):
    return Column(
        name,
        Boolean(create_constraint=True, name=f"valid_{name}"),
        nullable=False,
        server_default="0",
    )


def field(name, path, *, source="meta", type_=Text):
    return Column(name, type_, Computed(f"json_extract({source}, '$.{path}')"))


# Connections and credentials have different lifetimes. Provider secrets stay in their
# existing private files. linked_at prevents historical activity triggering actions.
accounts = Table("accounts", metadata, key("provider"), text("linked_at"))
mailbox_sync = Table(
    "mailbox_sync",
    metadata,
    key("account_id"),
    key("folder"),
    Column("uid_validity", Integer, nullable=False),
    Column("last_uid", Integer, nullable=False),
    CheckConstraint("last_uid >= 0", name="valid_uid"),
)
sync = Table(
    "sync",
    metadata,
    key("source"),
    Column("last", Text),
    Column("count", Integer, nullable=False),
    text("status"),
)
worker_health = Table(
    "worker_health", metadata, key("name"), Column("stamp", Float, nullable=False), text("state")
)
conversation_state = Table(
    "conversation_state",
    metadata,
    key("source"),
    key("chat_id"),
    Column("unread", Integer),
    flag("hidden"),
    CheckConstraint("unread >= 0", name="valid_count"),
)
telegram_history = Table(
    "telegram_history",
    metadata,
    key("chat_id"),
    text("scope"),
    Column("last_id", Integer, nullable=False),
)
whatsapp_cursors = Table(
    "whatsapp_cursors",
    metadata,
    key("chat_id"),
    text("address"),
    text("message_id"),
    flag("outgoing"),
    Column("timestamp", Integer, nullable=False),
)
history_scopes = Table("history_scopes", metadata, key("provider"), text("scope"))
whatsapp_history = Table("whatsapp_history", metadata, key("chat_id"), text("scope"))
profile_photos = Table(
    "profile_photos",
    metadata,
    key("source"),
    key("chat_id"),
    Column("expires", Float, nullable=False),
    Column("jpeg", LargeBinary),
)
blocked_senders = Table("blocked_senders", metadata, key("sender_id"))
push_devices = Table("push_devices", metadata, key("device"), document("registration"))
learned = Table("learned", metadata, key("source"), key("id"))
handled = Table("handled", metadata, key(), text("date"))

# A locator can point at a live account item which was never synced locally.
source_references = Table(
    "source_references", metadata, key(), text("kind"), text("date"), document("locator")
)
attention = Table(
    "attention",
    metadata,
    key(),
    text("record"),
    text("created"),
    text("status"),
    Column("summary", JSON),
    Column("finished", Text),
    Index("pending_reviews", "status", "created"),
)

chats = Table(
    "chats",
    metadata,
    key(),
    Column("title", Text),
    flag("archived"),
    Column("kind", Text, nullable=False, server_default="chat"),
    CheckConstraint("kind IN ('chat','updates')", name="valid_kind"),
)
Index("one_updates_thread", chats.c.kind, unique=True, sqlite_where=chats.c.kind == "updates")
turns = Table(
    "turns",
    metadata,
    key(),
    Column("thread", Text, ForeignKey("chats.id", ondelete="CASCADE"), nullable=False),
    text("question"),
    text("answer"),
    text("date"),
    document("result"),
    Column("status", Text, Computed("coalesce(json_extract(result,'$.status'),'complete')")),
    Column("input_kind", Text, Computed("coalesce(json_extract(result,'$.voiceInput'),'text')")),
    field("model", "model", source="result"),
    Index("thread_history", "thread", "date"),
    Index("turn_status", "status"),
)
# Background jobs and transient calls can also own tool activity.
tool_runs = Table(
    "tool_runs",
    metadata,
    text("turn"),
    document("entry"),
    field("tool", "name", source="entry"),
    Index("runs_by_turn", "turn"),
)
quotes = Table(
    "quotes",
    metadata,
    key(),
    Column("day", Date, nullable=False),
    Column("selection_order", Integer, nullable=False, unique=True),
    Column("selected_at", Text),
    text("text"),
    text("author"),
    text("source"),
    text("reason"),
    Index("quote_days", "day", "selection_order"),
)


def source_table(name, kind, *fields):
    """Each source accepts its provider's payload. Project frequently queried fields once."""
    return Table(
        name,
        metadata,
        key(),
        text("title"),
        text("body"),
        text("date"),
        text("source"),
        document("meta"),
        Column("kind", Text, Computed(f"'{kind}'")),
        *fields,
        Index(f"{name}_by_date", "date"),
    )


messages = source_table(
    "messages",
    "message",
    field("chat_id", "chat"),
    field("outgoing", "outgoing", type_=Boolean),
    field("reply_id", "reply"),
    Index("conversation_history", "source", "chat_id", "date"),
)
mail = source_table(
    "mail",
    "mail",
    field("provider", "provider"),
    field("message_id", "messageID"),
    field("mail_uid", "mailUID", type_=Integer),
    Index("mail_by_account", "provider", "message_id"),
)
events = source_table(
    "events",
    "event",
    field("uid", "uid"),
    field("occurrence", "occurrence"),
    field("ends_at", "end"),
    Index("event_occurrences", "occurrence"),
)
contacts = source_table("contacts", "contact", field("uid", "uid"))
workouts = source_table("workouts", "workout", field("duration_seconds", "duration", type_=Integer))
sleep = source_table("sleep_sessions", "sleep", field("ends_at", "end"))
drafts = Table(
    "drafts",
    metadata,
    key(),
    text("kind"),
    text("title"),
    text("body"),
    text("date"),
    text("source"),
    document("meta"),
    field("origin_id", "origin"),
    CheckConstraint("kind IN ('draft','mailbox','queued')", name="valid_state"),
    Index("draft_origin", "origin_id"),
)

discoveries = Table(
    "discoveries",
    metadata,
    key(),
    text("title"),
    text("body"),
    text("date"),
    text("source"),
    Column("url", Text),
    Column("category", Text),
    Column("reading_status", Text, nullable=False, server_default="unread"),
    flag("loved"),
    flag("dismissed"),
    Column("priority", Integer),
    document("content"),
    CheckConstraint("reading_status IN ('unread','read','later','hidden')", name="valid_reading"),
    Index("magazine", "dismissed", "reading_status", "date"),
)
discovery_origins = Table(
    "discovery_origins",
    metadata,
    Column(
        "discovery_id", Text, ForeignKey("discoveries.id", ondelete="CASCADE"), primary_key=True
    ),
    key("origin_id"),
    Column("position", Integer, nullable=False),
    Index("discoveries_from_source", "origin_id"),
)
discovery_art_attempts = Table(
    "discovery_art_attempts",
    metadata,
    Column("id", Text, ForeignKey("discoveries.id", ondelete="CASCADE"), primary_key=True),
    Column("attempts", Integer, nullable=False),
    Column("retry", Float, nullable=False),
)

# A single target, or a detached snapshot for an explicit save whose source disappeared.
saved_items = Table(
    "saved_items",
    metadata,
    key(),
    text("saved_at"),
    Column("discovery_id", Text, ForeignKey("discoveries.id"), unique=True),
    Column("turn_id", Text, ForeignKey("turns.id"), unique=True),
    Column("quote_id", Text, ForeignKey("quotes.id"), unique=True),
    Column("snapshot", JSON),
    CheckConstraint(
        "(discovery_id IS NOT NULL) + (turn_id IS NOT NULL) + (quote_id IS NOT NULL) + (snapshot IS NOT NULL) = 1",
        name="one_target",
    ),
    CheckConstraint("snapshot IS NULL OR json_valid(snapshot)", name="valid_snapshot"),
)
