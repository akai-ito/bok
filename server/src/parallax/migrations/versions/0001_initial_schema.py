"""First standalone Bok database. No personal data or conversion logic."""

import sqlalchemy as sa
from alembic import op

revision = "0001"
down_revision = None


def upgrade():
    op.create_table(
        "accounts",
        sa.Column("provider", sa.Text(), nullable=False),
        sa.Column("linked_at", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("provider", name=op.f("pk_accounts")),
    )
    op.create_table(
        "archive_items",
        sa.Column("record_id", sa.Text(), nullable=False),
        sa.Column("provider", sa.Text(), nullable=False),
        sa.Column("received_at", sa.Text(), nullable=False),
        sa.Column("state", sa.Text(), server_default="pending", nullable=False),
        sa.CheckConstraint(
            "state IN ('pending','complete','gap')", name=op.f("ck_archive_items_known_state")
        ),
        sa.PrimaryKeyConstraint("record_id", name=op.f("pk_archive_items")),
    )
    op.create_index(
        "archive_queue", "archive_items", ["provider", "state", "received_at"], unique=False
    )
    op.create_table(
        "archive_mail_history",
        sa.Column("provider", sa.Text(), nullable=False),
        sa.Column("folder", sa.Text(), nullable=False),
        sa.Column("account", sa.Text(), nullable=False),
        sa.Column("uid_validity", sa.Integer(), nullable=False),
        sa.Column("next_uid", sa.Integer(), nullable=False),
        sa.PrimaryKeyConstraint("provider", "folder", name=op.f("pk_archive_mail_history")),
    )
    op.create_table(
        "archive_settings",
        sa.Column("provider", sa.Text(), nullable=False),
        sa.Column("mode", sa.Text(), nullable=False),
        sa.Column("since", sa.Text(), nullable=False),
        sa.CheckConstraint(
            "mode IN ('on_demand','new','all')", name=op.f("ck_archive_settings_known_mode")
        ),
        sa.PrimaryKeyConstraint("provider", name=op.f("pk_archive_settings")),
    )
    op.create_table(
        "attention",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("record", sa.Text(), nullable=False),
        sa.Column("created", sa.Text(), nullable=False),
        sa.Column("status", sa.Text(), nullable=False),
        sa.Column("summary", sa.JSON(), nullable=True),
        sa.Column("finished", sa.Text(), nullable=True),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_attention")),
    )
    op.create_index("pending_reviews", "attention", ["status", "created"], unique=False)
    op.create_table(
        "blocked_senders",
        sa.Column("sender_id", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("sender_id", name=op.f("pk_blocked_senders")),
    )
    op.create_table(
        "chats",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=True),
        sa.Column(
            "archived",
            sa.Boolean(create_constraint=True, name="valid_archived"),
            server_default="0",
            nullable=False,
        ),
        sa.Column("kind", sa.Text(), server_default="chat", nullable=False),
        sa.CheckConstraint("kind IN ('chat','updates')", name=op.f("ck_chats_valid_kind")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_chats")),
    )
    op.create_index(
        "one_updates_thread",
        "chats",
        ["kind"],
        unique=True,
        sqlite_where=sa.text("kind = 'updates'"),
    )
    op.create_table(
        "contacts",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'contact'",
            ),
            nullable=True,
        ),
        sa.Column(
            "uid",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.uid')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_contacts")),
    )
    op.create_index("contacts_by_date", "contacts", ["date"], unique=False)
    op.create_table(
        "conversation_state",
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("chat_id", sa.Text(), nullable=False),
        sa.Column("unread", sa.Integer(), nullable=True),
        sa.Column(
            "hidden",
            sa.Boolean(create_constraint=True, name="valid_hidden"),
            server_default="0",
            nullable=False,
        ),
        sa.CheckConstraint("unread >= 0", name=op.f("ck_conversation_state_valid_count")),
        sa.PrimaryKeyConstraint("source", "chat_id", name=op.f("pk_conversation_state")),
    )
    op.create_table(
        "discoveries",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("url", sa.Text(), nullable=True),
        sa.Column("category", sa.Text(), nullable=True),
        sa.Column("reading_status", sa.Text(), server_default="unread", nullable=False),
        sa.Column(
            "loved",
            sa.Boolean(create_constraint=True, name="valid_loved"),
            server_default="0",
            nullable=False,
        ),
        sa.Column(
            "dismissed",
            sa.Boolean(create_constraint=True, name="valid_dismissed"),
            server_default="0",
            nullable=False,
        ),
        sa.Column("priority", sa.Integer(), nullable=True),
        sa.Column("content", sa.JSON(), nullable=False),
        sa.CheckConstraint(
            "reading_status IN ('unread','read','later','hidden')",
            name=op.f("ck_discoveries_valid_reading"),
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_discoveries")),
    )
    op.create_index(
        "magazine", "discoveries", ["dismissed", "reading_status", "date"], unique=False
    )
    op.create_table(
        "drafts",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("kind", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "origin_id",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.origin')",
            ),
            nullable=True,
        ),
        sa.CheckConstraint(
            "kind IN ('draft','mailbox','queued')", name=op.f("ck_drafts_valid_state")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_drafts")),
    )
    op.create_index("draft_origin", "drafts", ["origin_id"], unique=False)
    op.create_table(
        "events",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'event'",
            ),
            nullable=True,
        ),
        sa.Column(
            "uid",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.uid')",
            ),
            nullable=True,
        ),
        sa.Column(
            "occurrence",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.occurrence')",
            ),
            nullable=True,
        ),
        sa.Column(
            "ends_at",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.end')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_events")),
    )
    op.create_index("event_occurrences", "events", ["occurrence"], unique=False)
    op.create_index("events_by_date", "events", ["date"], unique=False)
    op.create_table(
        "file_garbage",
        sa.Column("sha256", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("sha256", name=op.f("pk_file_garbage")),
    )
    op.create_table(
        "files",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("sha256", sa.Text(), nullable=False),
        sa.Column("bytes", sa.Integer(), nullable=False),
        sa.Column("name", sa.Text(), nullable=False),
        sa.Column("mime", sa.Text(), nullable=False),
        sa.Column("workspace_path", sa.Text(), nullable=True),
        sa.Column("role", sa.Text(), nullable=False),
        sa.Column("created_at", sa.Text(), nullable=False),
        sa.CheckConstraint(
            "role IN ('upload','published','attachment')", name=op.f("ck_files_known_role")
        ),
        sa.CheckConstraint(
            "length(sha256) = 64 AND bytes > 0", name=op.f("ck_files_valid_content")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_files")),
    )
    op.create_index(op.f("ix_files_sha256"), "files", ["sha256"], unique=False)
    op.create_table(
        "handled",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_handled")),
    )
    op.create_table(
        "history_scopes",
        sa.Column("provider", sa.Text(), nullable=False),
        sa.Column("scope", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("provider", name=op.f("pk_history_scopes")),
    )
    op.create_table(
        "learned",
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("id", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("source", "id", name=op.f("pk_learned")),
    )
    op.create_table(
        "mail",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'mail'",
            ),
            nullable=True,
        ),
        sa.Column(
            "provider",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.provider')",
            ),
            nullable=True,
        ),
        sa.Column(
            "message_id",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.messageID')",
            ),
            nullable=True,
        ),
        sa.Column(
            "mail_uid",
            sa.Integer(),
            sa.Computed(
                "json_extract(meta, '$.mailUID')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_mail")),
    )
    op.create_index("mail_by_account", "mail", ["provider", "message_id"], unique=False)
    op.create_index("mail_by_date", "mail", ["date"], unique=False)
    op.create_table(
        "mailbox_sync",
        sa.Column("account_id", sa.Text(), nullable=False),
        sa.Column("folder", sa.Text(), nullable=False),
        sa.Column("uid_validity", sa.Integer(), nullable=False),
        sa.Column("last_uid", sa.Integer(), nullable=False),
        sa.CheckConstraint("last_uid >= 0", name=op.f("ck_mailbox_sync_valid_uid")),
        sa.PrimaryKeyConstraint("account_id", "folder", name=op.f("pk_mailbox_sync")),
    )
    op.create_table(
        "messages",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'message'",
            ),
            nullable=True,
        ),
        sa.Column(
            "chat_id",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.chat')",
            ),
            nullable=True,
        ),
        sa.Column(
            "outgoing",
            sa.Boolean(),
            sa.Computed(
                "json_extract(meta, '$.outgoing')",
            ),
            nullable=True,
        ),
        sa.Column(
            "reply_id",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.reply')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_messages")),
    )
    op.create_index("conversation_history", "messages", ["source", "chat_id", "date"], unique=False)
    op.create_index("messages_by_date", "messages", ["date"], unique=False)
    op.create_table(
        "model_settings",
        sa.Column("task", sa.Text(), nullable=False),
        sa.Column("configuration", sa.JSON(), nullable=False),
        sa.CheckConstraint(
            "json_valid(configuration) AND json_type(configuration) = 'object'",
            name=op.f("ck_model_settings_valid_configuration"),
        ),
        sa.PrimaryKeyConstraint("task", name=op.f("pk_model_settings")),
    )
    op.create_table(
        "profile_photos",
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("chat_id", sa.Text(), nullable=False),
        sa.Column("expires", sa.Float(), nullable=False),
        sa.Column("jpeg", sa.LargeBinary(), nullable=True),
        sa.PrimaryKeyConstraint("source", "chat_id", name=op.f("pk_profile_photos")),
    )
    op.create_table(
        "push_devices",
        sa.Column("device", sa.Text(), nullable=False),
        sa.Column("registration", sa.JSON(), nullable=False),
        sa.PrimaryKeyConstraint("device", name=op.f("pk_push_devices")),
    )
    op.create_table(
        "quotes",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("day", sa.Date(), nullable=False),
        sa.Column("selection_order", sa.Integer(), nullable=False),
        sa.Column("selected_at", sa.Text(), nullable=True),
        sa.Column("text", sa.Text(), nullable=False),
        sa.Column("author", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("reason", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_quotes")),
        sa.UniqueConstraint("selection_order", name=op.f("uq_quotes_selection_order")),
    )
    op.create_index("quote_days", "quotes", ["day", "selection_order"], unique=False)
    op.create_table(
        "settings",
        sa.Column("key", sa.Text(), nullable=False),
        sa.Column("value", sa.JSON(), nullable=False),
        sa.CheckConstraint(
            "json_valid(value) AND json_type(value) = 'object'",
            name=op.f("ck_settings_valid_group"),
        ),
        sa.PrimaryKeyConstraint("key", name=op.f("pk_settings")),
    )
    op.create_table(
        "sleep_sessions",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'sleep'",
            ),
            nullable=True,
        ),
        sa.Column(
            "ends_at",
            sa.Text(),
            sa.Computed(
                "json_extract(meta, '$.end')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_sleep_sessions")),
    )
    op.create_index("sleep_sessions_by_date", "sleep_sessions", ["date"], unique=False)
    op.create_table(
        "source_references",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("kind", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("locator", sa.JSON(), nullable=False),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_source_references")),
    )
    op.create_table(
        "sync",
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("last", sa.Text(), nullable=True),
        sa.Column("count", sa.Integer(), nullable=False),
        sa.Column("status", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("source", name=op.f("pk_sync")),
    )
    op.create_table(
        "telegram_history",
        sa.Column("chat_id", sa.Text(), nullable=False),
        sa.Column("scope", sa.Text(), nullable=False),
        sa.Column("last_id", sa.Integer(), nullable=False),
        sa.PrimaryKeyConstraint("chat_id", name=op.f("pk_telegram_history")),
    )
    op.create_table(
        "tool_runs",
        sa.Column("turn", sa.Text(), nullable=False),
        sa.Column("entry", sa.JSON(), nullable=False),
        sa.Column(
            "tool",
            sa.Text(),
            sa.Computed(
                "json_extract(entry, '$.name')",
            ),
            nullable=True,
        ),
    )
    op.create_index("runs_by_turn", "tool_runs", ["turn"], unique=False)
    op.create_table(
        "whatsapp_cursors",
        sa.Column("chat_id", sa.Text(), nullable=False),
        sa.Column("address", sa.Text(), nullable=False),
        sa.Column("message_id", sa.Text(), nullable=False),
        sa.Column(
            "outgoing",
            sa.Boolean(create_constraint=True, name="valid_outgoing"),
            server_default="0",
            nullable=False,
        ),
        sa.Column("timestamp", sa.Integer(), nullable=False),
        sa.PrimaryKeyConstraint("chat_id", name=op.f("pk_whatsapp_cursors")),
    )
    op.create_table(
        "whatsapp_history",
        sa.Column("chat_id", sa.Text(), nullable=False),
        sa.Column("scope", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("chat_id", name=op.f("pk_whatsapp_history")),
    )
    op.create_table(
        "worker_health",
        sa.Column("name", sa.Text(), nullable=False),
        sa.Column("stamp", sa.Float(), nullable=False),
        sa.Column("state", sa.Text(), nullable=False),
        sa.PrimaryKeyConstraint("name", name=op.f("pk_worker_health")),
    )
    op.create_table(
        "workouts",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("meta", sa.JSON(), nullable=False),
        sa.Column(
            "kind",
            sa.Text(),
            sa.Computed(
                "'workout'",
            ),
            nullable=True,
        ),
        sa.Column(
            "duration_seconds",
            sa.Integer(),
            sa.Computed(
                "json_extract(meta, '$.duration')",
            ),
            nullable=True,
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_workouts")),
    )
    op.create_index("workouts_by_date", "workouts", ["date"], unique=False)
    op.create_table(
        "attachment_files",
        sa.Column("record_id", sa.Text(), nullable=False),
        sa.Column("part", sa.Integer(), nullable=False),
        sa.Column("file_id", sa.Text(), nullable=False),
        sa.ForeignKeyConstraint(
            ["file_id"], ["files.id"], name=op.f("fk_attachment_files_file_id_files")
        ),
        sa.ForeignKeyConstraint(
            ["record_id"],
            ["archive_items.record_id"],
            name=op.f("fk_attachment_files_record_id_archive_items"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("record_id", "part", name=op.f("pk_attachment_files")),
    )
    op.create_index(
        op.f("ix_attachment_files_file_id"), "attachment_files", ["file_id"], unique=False
    )
    op.create_table(
        "discovery_art_attempts",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("retry", sa.Float(), nullable=False),
        sa.ForeignKeyConstraint(
            ["id"],
            ["discoveries.id"],
            name=op.f("fk_discovery_art_attempts_id_discoveries"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_discovery_art_attempts")),
    )
    op.create_table(
        "discovery_origins",
        sa.Column("discovery_id", sa.Text(), nullable=False),
        sa.Column("origin_id", sa.Text(), nullable=False),
        sa.Column("position", sa.Integer(), nullable=False),
        sa.ForeignKeyConstraint(
            ["discovery_id"],
            ["discoveries.id"],
            name=op.f("fk_discovery_origins_discovery_id_discoveries"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("discovery_id", "origin_id", name=op.f("pk_discovery_origins")),
    )
    op.create_index("discoveries_from_source", "discovery_origins", ["origin_id"], unique=False)
    op.create_table(
        "turns",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("thread", sa.Text(), nullable=False),
        sa.Column("question", sa.Text(), nullable=False),
        sa.Column("answer", sa.Text(), nullable=False),
        sa.Column("date", sa.Text(), nullable=False),
        sa.Column("result", sa.JSON(), nullable=False),
        sa.Column(
            "status",
            sa.Text(),
            sa.Computed(
                "coalesce(json_extract(result,'$.status'),'complete')",
            ),
            nullable=True,
        ),
        sa.Column(
            "input_kind",
            sa.Text(),
            sa.Computed(
                "coalesce(json_extract(result,'$.voiceInput'),'text')",
            ),
            nullable=True,
        ),
        sa.Column(
            "model",
            sa.Text(),
            sa.Computed(
                "json_extract(result, '$.model')",
            ),
            nullable=True,
        ),
        sa.ForeignKeyConstraint(
            ["thread"], ["chats.id"], name=op.f("fk_turns_thread_chats"), ondelete="CASCADE"
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_turns")),
    )
    op.create_index("thread_history", "turns", ["thread", "date"], unique=False)
    op.create_index("turn_status", "turns", ["status"], unique=False)
    op.create_table(
        "saved_items",
        sa.Column("id", sa.Text(), nullable=False),
        sa.Column("saved_at", sa.Text(), nullable=False),
        sa.Column("discovery_id", sa.Text(), nullable=True),
        sa.Column("turn_id", sa.Text(), nullable=True),
        sa.Column("quote_id", sa.Text(), nullable=True),
        sa.Column("snapshot", sa.JSON(), nullable=True),
        sa.CheckConstraint(
            "(discovery_id IS NOT NULL) + (turn_id IS NOT NULL) + (quote_id IS NOT NULL) + (snapshot IS NOT NULL) = 1",
            name=op.f("ck_saved_items_one_target"),
        ),
        sa.CheckConstraint(
            "snapshot IS NULL OR json_valid(snapshot)", name=op.f("ck_saved_items_valid_snapshot")
        ),
        sa.ForeignKeyConstraint(
            ["discovery_id"],
            ["discoveries.id"],
            name=op.f("fk_saved_items_discovery_id_discoveries"),
        ),
        sa.ForeignKeyConstraint(
            ["quote_id"], ["quotes.id"], name=op.f("fk_saved_items_quote_id_quotes")
        ),
        sa.ForeignKeyConstraint(
            ["turn_id"], ["turns.id"], name=op.f("fk_saved_items_turn_id_turns")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_saved_items")),
        sa.UniqueConstraint("discovery_id", name=op.f("uq_saved_items_discovery_id")),
        sa.UniqueConstraint("quote_id", name=op.f("uq_saved_items_quote_id")),
        sa.UniqueConstraint("turn_id", name=op.f("uq_saved_items_turn_id")),
    )
    op.create_table(
        "turn_files",
        sa.Column("turn_id", sa.Text(), nullable=False),
        sa.Column("role", sa.Text(), nullable=False),
        sa.Column("position", sa.Integer(), nullable=False),
        sa.Column("file_id", sa.Text(), nullable=False),
        sa.CheckConstraint(
            "role IN ('uploads','files') AND position >= 0",
            name=op.f("ck_turn_files_valid_position"),
        ),
        sa.ForeignKeyConstraint(
            ["file_id"], ["files.id"], name=op.f("fk_turn_files_file_id_files")
        ),
        sa.ForeignKeyConstraint(
            ["turn_id"], ["turns.id"], name=op.f("fk_turn_files_turn_id_turns"), ondelete="CASCADE"
        ),
        sa.PrimaryKeyConstraint("turn_id", "role", "position", name=op.f("pk_turn_files")),
    )
    op.create_index(op.f("ix_turn_files_file_id"), "turn_files", ["file_id"], unique=False)
    op.create_table(
        "saved_files",
        sa.Column("saved_id", sa.Text(), nullable=False),
        sa.Column("file_id", sa.Text(), nullable=False),
        sa.ForeignKeyConstraint(
            ["file_id"], ["files.id"], name=op.f("fk_saved_files_file_id_files")
        ),
        sa.ForeignKeyConstraint(
            ["saved_id"],
            ["saved_items.id"],
            name=op.f("fk_saved_files_saved_id_saved_items"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("saved_id", "file_id", name=op.f("pk_saved_files")),
    )
    op.create_index(op.f("ix_saved_files_file_id"), "saved_files", ["file_id"], unique=False)
    for statement in VIEWS:
        op.execute(statement)


# Domain tables are authoritative. A consistent seven-column shape is only needed at
# the boundary where Library, global search and the assistant combine different sources.
VIEWS = (
    """CREATE VIEW discovery_items AS
    SELECT d.id,'discovery' AS kind,d.title,d.body,d.date,d.source,
       json_patch(
          CASE WHEN json_type(d.content,'$.discovery') = 'object' THEN
            json_set(d.content,'$.discovery.origins',json((
               SELECT json_group_array(origin_id) FROM (
                 SELECT origin_id FROM discovery_origins WHERE discovery_id=d.id ORDER BY position
               ))))
          ELSE d.content END,
          json_object('link',d.url,'category',d.category,'priority',d.priority,
             'loved',json(CASE WHEN d.loved THEN 'true' ELSE 'false' END),
             'reading',d.reading_status,
             'state',CASE WHEN d.dismissed THEN 'dismissed' WHEN s.id IS NOT NULL THEN 'saved' ELSE 'new' END)
       ) AS meta
    FROM discoveries d LEFT JOIN saved_items s ON s.discovery_id=d.id""",
    """CREATE VIEW saved_library AS
    SELECT s.id,'saved' AS kind,
      coalesce(d.title,substr(t.question,1,150),substr(q.line,1,150),json_extract(s.snapshot,'$.title')) AS title,
      coalesce(d.body,t.answer,q.line || char(10,10) || '— ' || q.author || char(10,10) ||
        q.source || char(10,10) || q.reason,json_extract(s.snapshot,'$.body')) AS body,
      s.saved_at AS date,'Saved' AS source,
      CASE WHEN d.id IS NOT NULL THEN json_set(json_remove(d.meta,'$.state'),'$.origin',d.id,'$.publisher',d.source)
           WHEN t.id IS NOT NULL THEN json_object('from','Conversation','origin','chat-'||t.id)
           WHEN q.id IS NOT NULL THEN json_object('from','Daily quote','quote_id',q.id)
           ELSE json_extract(s.snapshot,'$.meta') END AS meta
    FROM saved_items s
    LEFT JOIN discovery_items d ON d.id=s.discovery_id
    LEFT JOIN turns t ON t.id=s.turn_id
    LEFT JOIN (SELECT *,CASE WHEN text LIKE '“%' OR text LIKE '"%' THEN text ELSE '“'||text||'”' END AS line FROM quotes) q
      ON q.id=s.quote_id""",
    "CREATE VIEW library AS "
    + " UNION ALL ".join(
        f"SELECT id,kind,title,body,date,source,meta FROM {table}"
        for table in (
            "mail",
            "messages",
            "events",
            "contacts",
            "drafts",
            "workouts",
            "sleep_sessions",
            "discovery_items",
            "saved_library",
        )
    ),
)


def downgrade():
    raise RuntimeError("Restore the verified previous data directory and application together.")
