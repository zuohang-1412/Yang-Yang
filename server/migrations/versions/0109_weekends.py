"""Shared weekend invitations."""

import sqlalchemy as sa
from alembic import op

revision = "0109"
down_revision = "0108"


def upgrade():
    op.create_table(
        "weekends",
        sa.Column("seq", sa.Integer(), primary_key=True),
        sa.Column("task", sa.Uuid(), unique=True, nullable=False),
        sa.Column("child", sa.Uuid(), nullable=False),
        sa.Column("parent", sa.Uuid(), nullable=False),
        sa.Column("data", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from weekends)")):
        raise RuntimeError("不能降级有周末待办的库")
    op.drop_table("weekends")
