"""Encrypted event posts and action metadata."""

import sqlalchemy as sa
from alembic import op

revision = "0136"
down_revision = "0135"


def upgrade():
    op.create_table(
        "event_post",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("thread", sa.Uuid(), nullable=False, index=True),
        sa.Column("actor", sa.Uuid(), nullable=False),
        sa.Column("operation", sa.Uuid(), nullable=False),
        sa.Column("action", sa.String(), nullable=False),
        sa.Column("sealed", sa.LargeBinary(), nullable=False),
        sa.Column("photo", sa.LargeBinary(), nullable=False),
        sa.Column("at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.UniqueConstraint("thread", "actor", "operation"),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from event_post)")):
        raise RuntimeError("保留事项讨论和审计")
    op.drop_table("event_post")
