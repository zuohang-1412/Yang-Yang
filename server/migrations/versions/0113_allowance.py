"""Chores and personal allowance."""

import sqlalchemy as sa
from alembic import op

revision = "0113"
down_revision = "0112"


def upgrade():
    op.create_table(
        "chore_agreements",
        sa.Column("seq", sa.Integer(), primary_key=True),
        sa.Column("key", sa.Uuid(), unique=True, nullable=False),
        sa.Column("child", sa.Uuid(), nullable=False),
        sa.Column("parent", sa.Uuid(), nullable=True),
        sa.Column("data", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from chore_agreements)")):
        raise RuntimeError("不能降级有家务或零花钱的库")
    op.drop_table("chore_agreements")
