"""Per-source decisions and report access, without private answers."""

import sqlalchemy as sa
from alembic import op

revision = "0135"
down_revision = "0134"


def upgrade():
    op.create_table(
        "monthly_event",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("actor", sa.Uuid(), nullable=False),
        sa.Column("source", sa.String(), nullable=False),
        sa.Column("event", sa.String(), nullable=False),
        sa.Column("at", sa.DateTime(timezone=True), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from monthly_event)")):
        raise RuntimeError("保留月报选择与审计")
    op.drop_table("monthly_event")
