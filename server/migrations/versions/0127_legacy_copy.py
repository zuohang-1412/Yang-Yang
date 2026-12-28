"""One drill receipt per owner, recipient and original."""

import sqlalchemy as sa
from alembic import op

revision = "0127"
down_revision = "0126"


def upgrade():
    op.create_table(
        "legacy_copy",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("account", sa.Uuid(), primary_key=True),
        sa.Column("item", sa.String(), primary_key=True),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
        sa.Column("stamp", sa.String(), nullable=False),
        sa.Column("receipt", sa.Uuid(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from legacy_copy)")):
        raise RuntimeError("不能降级已有领取记录的库")
    op.drop_table("legacy_copy")
