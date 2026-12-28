"""Keep response decisions independent of source permissions."""

import sqlalchemy as sa
from alembic import op

revision = "0119"
down_revision = "0118"


def upgrade():
    op.create_table(
        "gift_invitations",
        sa.Column("ref", sa.String(64), primary_key=True),
        sa.Column("family", sa.Uuid(), nullable=False),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("recipient", sa.Uuid(), nullable=False),
        sa.Column("event", sa.String(), nullable=False),
        sa.Column("entries", sa.JSON(), nullable=False),
        sa.Column("state", sa.String(), nullable=False),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from gift_invitations)")):
        raise RuntimeError("不能降级已有成长礼邀请或答复记录的库")
    op.drop_table("gift_invitations")
