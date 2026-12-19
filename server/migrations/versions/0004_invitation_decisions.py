"""Add a server-side deadline and invitation states."""

import sqlalchemy as sa
from alembic import op

revision = "0004"
down_revision = "0003"


def upgrade() -> None:
    op.add_column(
        "partner_invitations", sa.Column("expires_at", sa.DateTime(timezone=True), nullable=True)
    )
    # 旧邀请从发出时间计算，不能靠升级重置期限。
    op.execute("UPDATE partner_invitations SET expires_at = created_at + interval '168 hours'")
    op.alter_column("partner_invitations", "expires_at", nullable=False)
    op.create_check_constraint(
        "partner_invitation_status",
        "partner_invitations",
        "status IN ('pending', 'accepted', 'withdrawn', 'declined', 'expired')",
    )


def downgrade() -> None:
    op.drop_constraint("partner_invitation_status", "partner_invitations", type_="check")
    op.drop_column("partner_invitations", "expires_at")
