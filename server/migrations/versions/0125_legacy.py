"""Keep the revision even after withdrawal."""

import sqlalchemy as sa
from alembic import op

revision = "0125"
down_revision = "0124"


def upgrade():
    op.create_table(
        "legacy_intent",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("account", sa.Uuid(), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("policy", sa.String(), nullable=False),
        sa.Column("plans", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from legacy_intent)")):
        raise RuntimeError("不能降级已有传承安排或撤回记录的库")
    op.drop_table("legacy_intent")
