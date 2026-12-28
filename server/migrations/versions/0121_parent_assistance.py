"""Encrypted single arrangements scoped to original memberships."""

import sqlalchemy as sa
from alembic import op

revision = "0121"
down_revision = "0120"


def upgrade():
    op.create_table(
        "parent_assistance",
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("family", sa.Uuid(), primary_key=True),
        *(sa.Column(k, sa.Uuid(), nullable=False) for k in ("parent", "child", "owner", "helper")),
        sa.Column("state", sa.String(), nullable=False),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from parent_assistance)")):
        raise RuntimeError("不能降级已有协助记录的库")
    op.drop_table("parent_assistance")
