"""Bind a single artwork to one accepted child relationship."""

import sqlalchemy as sa
from alembic import op

revision = "0103"
down_revision = "0102"


def upgrade():
    op.add_column("artworks", sa.Column("invitation", sa.Uuid()))
    op.add_column(
        "artworks", sa.Column("revision", sa.Integer(), nullable=False, server_default="0")
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from artworks)")):
        raise RuntimeError("不能丢失作品分享或撤回记录")
    op.drop_column("artworks", "revision")
    op.drop_column("artworks", "invitation")
