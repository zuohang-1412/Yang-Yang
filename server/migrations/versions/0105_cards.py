"""Owner-scoped external card opening balances."""

import sqlalchemy as sa
from alembic import op

revision = "0105"
down_revision = "0104"


def upgrade():
    op.create_table(
        "card_openings",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("card", sa.Uuid(), primary_key=True),
        sa.Column("snapshot", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from card_openings)")):
        raise RuntimeError("不能丢失旧卡")
    op.drop_table("card_openings")
