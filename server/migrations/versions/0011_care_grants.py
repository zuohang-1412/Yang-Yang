"""care_grants

Revision ID: 0011
Revises: 0010
Create Date: 2026-12-20 03:41:34.469839

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0011"
down_revision: str | Sequence[str] | None = "0010"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "care_grants",
        sa.Column("grant_id", sa.Uuid(), nullable=False),
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("child_id", sa.Uuid(), nullable=False),
        sa.Column("elder_id", sa.Uuid(), nullable=False),
        sa.Column("link_invitation_id", sa.Uuid(), nullable=False),
        sa.Column("sender_id", sa.Uuid(), nullable=False),
        sa.Column("recipient_id", sa.Uuid(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("category", sa.String(length=12), nullable=False),
        sa.Column("access", sa.String(length=12), nullable=False),
        sa.Column("starts_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ends_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.Column("status", sa.String(length=12), nullable=False),
        sa.CheckConstraint("access IN ('view','record')", name="care_access"),
        sa.CheckConstraint("category IN ('sleep','food')", name="care_category"),
        sa.CheckConstraint(
            "status IN ('pending','accepted','declined','expired','revoked','stale')",
            name="care_status",
        ),
        sa.CheckConstraint("ends_at>starts_at", name="care_period"),
        sa.CheckConstraint("sender_id <> recipient_id", name="care_two_accounts"),
        sa.ForeignKeyConstraint(
            ["family_id", "child_id", "elder_id"],
            ["elder_links.family_id", "elder_links.child_id", "elder_links.elder_id"],
        ),
        sa.ForeignKeyConstraint(
            ["link_invitation_id"],
            ["elder_invitations.invitation_id"],
        ),
        sa.ForeignKeyConstraint(
            ["recipient_id"],
            ["accounts.account_id"],
        ),
        sa.ForeignKeyConstraint(
            ["sender_id"],
            ["accounts.account_id"],
        ),
        sa.PrimaryKeyConstraint("grant_id"),
        sa.UniqueConstraint("sender_id", "request_id", name="care_request_once"),
    )
    op.create_index(
        op.f("ix_care_grants_recipient_id"), "care_grants", ["recipient_id"], unique=False
    )
    op.create_index(op.f("ix_care_grants_sender_id"), "care_grants", ["sender_id"], unique=False)
    op.create_table(
        "care_samples",
        sa.Column("sample_id", sa.Uuid(), nullable=False),
        sa.Column("grant_id", sa.Uuid(), nullable=False),
        sa.Column("author_id", sa.Uuid(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("recorded_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["author_id"],
            ["accounts.account_id"],
        ),
        sa.ForeignKeyConstraint(
            ["grant_id"],
            ["care_grants.grant_id"],
        ),
        sa.PrimaryKeyConstraint("sample_id"),
        sa.UniqueConstraint("author_id", "request_id", name="care_sample_once"),
    )
    op.create_index(op.f("ix_care_samples_grant_id"), "care_samples", ["grant_id"], unique=False)


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_index(op.f("ix_care_samples_grant_id"), table_name="care_samples")
    op.drop_table("care_samples")
    op.drop_index(op.f("ix_care_grants_sender_id"), table_name="care_grants")
    op.drop_index(op.f("ix_care_grants_recipient_id"), table_name="care_grants")
    op.drop_table("care_grants")
