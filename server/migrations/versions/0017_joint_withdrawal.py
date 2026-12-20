"""joint_withdrawal

Revision ID: 0017
Revises: 0016
Create Date: 2026-12-20 09:43:55.510949

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0017"
down_revision: str | Sequence[str] | None = "0016"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def update_checks(*, withdrawal: bool):
    reason = "reason IN ('unreachable','qualification','declined')"
    stages = "'submitted','needs_info','supplemented','returned','appealed','closed'"
    if withdrawal:
        reason = (
            f"({reason} AND invitation_id IS NOT NULL AND authorization_ref IS NULL "
            "AND child_id IS NULL AND manager_id IS NULL) OR "
            "(reason='withdrawal' AND invitation_id IS NULL AND authorization_ref IS NOT NULL "
            "AND child_id IS NOT NULL AND manager_id IS NOT NULL)"
        )
        stages += ",'revoked','restored'"
    op.drop_constraint("review_reason", "child_review_cases", type_="check")
    op.create_check_constraint("review_reason", "child_review_cases", reason)
    op.drop_constraint("review_step", "child_review_events", type_="check")
    op.create_check_constraint("review_step", "child_review_events", f"status IN ({stages})")


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column(
        "child_managers", sa.Column("suspended_at", sa.DateTime(timezone=True), nullable=True)
    )
    op.add_column("child_review_cases", sa.Column("authorization_ref", sa.Uuid(), nullable=True))
    op.add_column("child_review_cases", sa.Column("child_id", sa.Uuid(), nullable=True))
    op.add_column("child_review_cases", sa.Column("manager_id", sa.Uuid(), nullable=True))
    op.alter_column("child_review_cases", "invitation_id", existing_type=sa.UUID(), nullable=True)
    op.create_unique_constraint(
        "unique_authorization_review", "child_review_cases", ["authorization_ref"]
    )
    op.create_foreign_key(
        "review_management",
        "child_review_cases",
        "child_managers",
        ["child_id", "manager_id"],
        ["child_id", "account_id"],
    )

    op.create_check_constraint(
        "suspend_joint_only",
        "child_managers",
        "suspended_at IS NULL OR (role='joint' AND suspended_at >= starts_at)",
    )
    update_checks(withdrawal=True)


def downgrade() -> None:
    """已受理撤回时拒绝降级，避免误恢复权限或遗漏处理记录。"""
    if op.get_bind().scalar(
        sa.text(
            "SELECT EXISTS (SELECT FROM child_review_cases WHERE reason='withdrawal') OR EXISTS (SELECT FROM child_managers WHERE suspended_at IS NOT NULL)"
        )
    ):
        raise RuntimeError("存在共同代管撤回记录，不能直接降级。")
    update_checks(withdrawal=False)
    op.drop_constraint("suspend_joint_only", "child_managers", type_="check")
    op.drop_constraint("review_management", "child_review_cases", type_="foreignkey")
    op.drop_constraint("unique_authorization_review", "child_review_cases", type_="unique")
    op.alter_column("child_review_cases", "invitation_id", existing_type=sa.UUID(), nullable=False)
    op.drop_column("child_review_cases", "manager_id")
    op.drop_column("child_review_cases", "child_id")
    op.drop_column("child_review_cases", "authorization_ref")
    op.drop_column("child_managers", "suspended_at")
