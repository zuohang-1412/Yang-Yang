"""Private enrollment items with one revocable reader."""

import sqlalchemy as sa
from alembic import op

revision = "0101"
down_revision = "0100"


def upgrade():
    op.create_table(
        "enrollment",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("family", sa.Uuid(), nullable=False),
        sa.Column("child", sa.Uuid(), nullable=False),
        sa.Column("authorization", sa.Uuid(), nullable=False),
        sa.Column("kind", sa.Text(), nullable=False),
        sa.Column("content", sa.Text(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("invitation", sa.Uuid()),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from enrollment)")):
        raise RuntimeError("不能丢失入园资料")
    op.drop_table("enrollment")
