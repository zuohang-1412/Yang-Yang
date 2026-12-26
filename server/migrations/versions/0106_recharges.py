"""Private card payments."""

import sqlalchemy as sa
from alembic import op

revision = "0106"
down_revision = "0105"


def upgrade():
    op.create_table(
        "card_recharges",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("card", sa.Uuid(), nullable=False),
        sa.Column("payment", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
        sa.ForeignKeyConstraint(
            ["owner", "card"], ["card_openings.owner", "card_openings.card"], ondelete="CASCADE"
        ),
        sa.UniqueConstraint("owner", "payment"),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from card_recharges)")):
        raise RuntimeError("不能丢失充值流水")
    op.drop_table("card_recharges")
