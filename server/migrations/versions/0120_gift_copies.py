"""Store independent copies by permanent person."""

import sqlalchemy as sa
from alembic import op

revision = "0120"
down_revision = "0119"


def upgrade():
    op.create_table(
        "received_gifts",
        sa.Column("ref", sa.String(64), primary_key=True),
        sa.Column("owner", sa.Uuid(), nullable=False, index=True),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text("select exists(select from gift_invitations) or exists(select from received_gifts)")
    ):
        raise RuntimeError("不能降级已有邀请或副本的库")
    op.drop_table("received_gifts")
