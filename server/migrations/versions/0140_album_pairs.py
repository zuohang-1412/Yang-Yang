"""Per-album collaboration."""

import sqlalchemy as sa
from alembic import op

revision = "0140"
down_revision = "0139"


def upgrade():
    op.create_table(
        "album_pairs",
        sa.Column("room", sa.String(), primary_key=True),
        sa.Column("family", sa.Uuid(), nullable=False),
        sa.Column("album", sa.String(), nullable=False),
        sa.Column("admin", sa.Uuid(), nullable=False),
        sa.Column("guest", sa.Uuid(), nullable=False),
        sa.Column("stamp", sa.JSON(), nullable=False),
        sa.Column("rights", sa.Integer(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("entries", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM album_pairs)")):
        raise RuntimeError("保留协作与撤权记录")
    op.drop_table("album_pairs")
