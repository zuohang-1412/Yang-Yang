"""elder_invitations

Revision ID: 0009
Revises: 0008
Create Date: 2026-12-20 02:28:51.106207

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0009"
down_revision: str | Sequence[str] | None = "0008"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "elder_invitations",
        sa.Column("invitation_id", sa.Uuid(), nullable=False),
        sa.Column("sender_id", sa.Uuid(), nullable=False),
        sa.Column("recipient_id", sa.Uuid(), nullable=False),
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("child_id", sa.Uuid(), nullable=False),
        sa.Column("role", sa.String(length=28), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("status", sa.String(length=16), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "role IN ('maternal_grandmother','maternal_grandfather','paternal_grandfather','paternal_grandmother')",
            name="elder_role",
        ),
        sa.CheckConstraint(
            "status IN ('pending','accepted','declined','withdrawn','expired','stale')",
            name="elder_invite_state",
        ),
        sa.CheckConstraint("sender_id <> recipient_id", name="elder_different_accounts"),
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
        sa.UniqueConstraint("sender_id", "request_id", name="unique_elder_request"),
    )
    op.create_index(
        "elder_pending_per_child",
        "elder_invitations",
        ["family_id", "child_id", "recipient_id"],
        unique=True,
        postgresql_where=sa.text("status='pending'"),
    )
    op.create_index(
        op.f("ix_elder_invitations_recipient_id"),
        "elder_invitations",
        ["recipient_id"],
        unique=False,
    )
    op.create_table(
        "elder_links",
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("child_id", sa.Uuid(), nullable=False),
        sa.Column("elder_id", sa.Uuid(), nullable=False),
        sa.Column("invitation_id", sa.Uuid(), nullable=False),
        sa.Column(
            "confirmed_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.CheckConstraint("child_id <> elder_id", name="elder_distinct_person"),
        sa.ForeignKeyConstraint(
            ["family_id", "child_id"],
            ["memberships.family_id", "memberships.person_id"],
        ),
        sa.ForeignKeyConstraint(
            ["family_id", "elder_id"],
            ["memberships.family_id", "memberships.person_id"],
        ),
        sa.ForeignKeyConstraint(
            ["invitation_id"],
            ["elder_invitations.invitation_id"],
        ),
        sa.PrimaryKeyConstraint("family_id", "child_id", "elder_id"),
        sa.UniqueConstraint("invitation_id"),
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_table("elder_links")
    op.drop_index(op.f("ix_elder_invitations_recipient_id"), table_name="elder_invitations")
    op.drop_index(
        "elder_pending_per_child",
        table_name="elder_invitations",
        postgresql_where=sa.text("status='pending'"),
    )
    op.drop_table("elder_invitations")
