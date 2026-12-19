"""parent_invitations

Revision ID: 0008
Revises: 0007
Create Date: 2026-12-20 02:04:30.475798

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0008"
down_revision: str | Sequence[str] | None = "0007"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "parent_invitations",
        sa.Column("invitation_id", sa.Uuid(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("child_id", sa.Uuid(), nullable=False),
        sa.Column("sender_id", sa.Uuid(), nullable=False),
        sa.Column("recipient_id", sa.Uuid(), nullable=False),
        sa.Column("kind", sa.String(length=16), nullable=False),
        sa.Column("status", sa.String(length=16), nullable=False),
        sa.Column("at_registration", sa.Boolean(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("recipient_agreed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("confirmed_role", sa.String(length=8), nullable=True),
        sa.CheckConstraint("confirmed_role IN ('mother','father')", name="confirmed_parent_role"),
        sa.CheckConstraint("kind IN ('parent','joint_basic')", name="parent_invitation_purpose"),
        sa.CheckConstraint(
            "status IN ('pending','accepted','withdrawn','declined','expired','stale')",
            name="parent_invitation_status",
        ),
        sa.CheckConstraint("sender_id <> recipient_id", name="distinct_adults"),
        sa.ForeignKeyConstraint(
            ["family_id", "child_id"],
            ["memberships.family_id", "memberships.person_id"],
        ),
        sa.ForeignKeyConstraint(
            ["recipient_id"],
            ["accounts.account_id"],
        ),
        sa.ForeignKeyConstraint(
            ["sender_id"],
            ["accounts.account_id"],
        ),
        sa.PrimaryKeyConstraint("invitation_id"),
        sa.UniqueConstraint("sender_id", "request_id", name="unique_parent_request"),
    )
    op.create_index(
        op.f("ix_parent_invitations_recipient_id"),
        "parent_invitations",
        ["recipient_id"],
        unique=False,
    )
    op.create_index(
        "one_pending_parent_action",
        "parent_invitations",
        ["family_id", "child_id", "recipient_id"],
        unique=True,
        postgresql_where=sa.text("status='pending'"),
    )
    op.create_table(
        "joint_reviewers",
        sa.Column("invitation_id", sa.Uuid(), nullable=False),
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("approved", sa.Boolean(), nullable=True),
        sa.Column("reviewed_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "(approved IS NULL) = (reviewed_at IS NULL)", name="joint_decision_time"
        ),
        sa.ForeignKeyConstraint(
            ["account_id"],
            ["accounts.account_id"],
        ),
        sa.ForeignKeyConstraint(
            ["invitation_id"],
            ["parent_invitations.invitation_id"],
        ),
        sa.PrimaryKeyConstraint("invitation_id", "account_id"),
    )
    op.add_column(
        "memberships",
        sa.Column(
            "member_ref", sa.Uuid(), server_default=sa.text("gen_random_uuid()"), nullable=False
        ),
    )
    op.create_unique_constraint("uq_memberships_member_ref", "memberships", ["member_ref"])


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_constraint("uq_memberships_member_ref", "memberships", type_="unique")
    op.drop_column("memberships", "member_ref")
    op.drop_table("joint_reviewers")
    op.drop_index(
        "one_pending_parent_action",
        table_name="parent_invitations",
        postgresql_where=sa.text("status='pending'"),
    )
    op.drop_index(op.f("ix_parent_invitations_recipient_id"), table_name="parent_invitations")
    op.drop_table("parent_invitations")
