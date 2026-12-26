"""One pickup, two independent invitation slots."""

import sqlalchemy as sa
from alembic import op

revision = "0099"
down_revision = "0098"


def upgrade():
    op.create_table(
        "pickups",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("family", sa.Uuid(), nullable=False),
        sa.Column("child", sa.Uuid(), nullable=False),
        sa.Column("at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("original", sa.Text(), nullable=False),
        sa.Column("place", sa.Text(), nullable=False),
        sa.Column("active", sa.Uuid()),
        sa.Column("pending", sa.Uuid()),
        sa.Column("revision", sa.Integer(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from pickups)")):
        raise RuntimeError("不能丢失接送安排")
    op.drop_table("pickups")
