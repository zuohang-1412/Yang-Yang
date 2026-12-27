"""Single-reader grants for child-authored notes."""

import sqlalchemy as sa
from alembic import op

revision = "0108"
down_revision = "0107"


def upgrade():
    op.create_table(
        "child_works",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("record", sa.Uuid(), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("reader", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from child_works)")):
        raise RuntimeError("不能降级有作品分享或撤回记录的库")
    op.drop_table("child_works")
