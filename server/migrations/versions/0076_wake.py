import sqlalchemy as sa
from alembic import op

revision = "0076"
down_revision = "0075"
table = "sleep_starts"
columns = {
    "ended": sa.DateTime(timezone=True),
    "end_recorded": sa.DateTime(timezone=True),
    "end_author": sa.String,
    "end_actor": sa.Uuid,
    "end_request": sa.Uuid,
    "end_target": sa.String,
}


def upgrade():
    for name, kind in columns.items():
        op.add_column(table, sa.Column(name, kind))
    op.drop_constraint("sleep_starts_child_id_key", table)
    op.create_index(
        "one_open_sleep",
        table,
        ["child_id"],
        unique=True,
        postgresql_where=sa.text("ended is null"),
    )
    op.create_unique_constraint("wake_retry", table, ["end_actor", "end_request"])
    op.create_check_constraint("wake_order", table, "ended >= occurred")


def downgrade():
    op.execute("LOCK TABLE sleep_starts IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text("select exists(select from sleep_starts where ended is not null)")
    ):
        raise RuntimeError("降级会丢失醒来记录")
    op.drop_index("one_open_sleep", table_name=table)
    op.create_unique_constraint("sleep_starts_child_id_key", table, ["child_id"])
    op.drop_constraint("wake_retry", table)
    op.drop_constraint("wake_order", table)
    for name in columns:
        op.drop_column(table, name)
