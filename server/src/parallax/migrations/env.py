"""Keep startup and development migrations on the same connection as their lock."""

from alembic import context
from sqlalchemy import engine_from_config

from parallax.database.schema import metadata


def migrate(connection):
    context.configure(
        connection=connection,
        target_metadata=metadata,
        render_as_batch=True,
        transactional_ddl=True,
    )
    with context.begin_transaction():
        context.run_migrations()


if "connection" in context.config.attributes:
    migrate(context.config.attributes["connection"])
else:
    # The CLI uses a disposable database, separate from the service.
    engine = engine_from_config(context.config.get_section("alembic"), prefix="sqlalchemy.")
    with engine.begin() as connection:
        connection.exec_driver_sql("BEGIN IMMEDIATE")
        migrate(connection)
