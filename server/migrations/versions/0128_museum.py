"""Family museum originals and per-viewer grants."""

import sqlalchemy as sa
from alembic import op

revision = "0128"
down_revision = "0127"


def upgrade():
    op.create_table(
        "museum_original",
        sa.Column("family", sa.Uuid(), primary_key=True),
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("owner", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
        sa.Column("grants", sa.JSON(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from museum_original)")):
        raise RuntimeError("已有记忆馆记录，禁止降级")
    op.drop_table("museum_original")
