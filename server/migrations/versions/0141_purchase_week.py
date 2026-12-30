"""Weekly delegated purchase journal."""

import sqlalchemy as sa
from alembic import op

revision = "0141"
down_revision = "0140"


def upgrade():
    op.create_table(
        "purchase_weeks",
        sa.Column("family", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("monday", sa.String(), primary_key=True),
        sa.Column("journal", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM purchase_weeks)")):
        raise RuntimeError("存在限额代买记录，不可降级")
    op.drop_table("purchase_weeks")
