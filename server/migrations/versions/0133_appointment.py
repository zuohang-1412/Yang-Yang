"""One appointment per partnership."""

import sqlalchemy as sa
from alembic import op

revision = "0133"
down_revision = "0132"


def upgrade():
    op.create_table(
        "appointment",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("recipient", sa.Uuid(), nullable=False),
        sa.Column("kind", sa.String(), nullable=False),
        sa.Column("due", sa.Integer(), nullable=False),
        sa.Column("mode", sa.String(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("author_sent", sa.Boolean(), nullable=False),
        sa.Column("recipient_sent", sa.Boolean(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from appointment)")):
        raise RuntimeError("保留相约提醒")
    op.drop_table("appointment")
