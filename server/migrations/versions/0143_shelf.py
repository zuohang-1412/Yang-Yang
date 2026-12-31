"""Versioned reading positions."""

import sqlalchemy as sa
from alembic import op

revision = "0143"
down_revision = "0142"


def upgrade():
    op.create_table(
        "shelf_books",
        sa.Column("book", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), nullable=False),
        sa.Column("reader", sa.Uuid()),
        sa.Column("payload", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM shelf_books)")):
        raise RuntimeError("存在书架记录，不可降级")
    op.drop_table("shelf_books")
