"""child_review

Revision ID: 0015
Revises: 0014
Create Date: 2026-12-20 05:53:02.117155

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0015"
down_revision: str | Sequence[str] | None = "0014"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "child_review_cases",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("invitation_id", sa.Uuid(), nullable=False),
        sa.Column("requester_id", sa.Uuid(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("reason", sa.String(length=16), nullable=False),
        sa.Column("closed_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "reason IN ('unreachable','qualification','declined')", name="review_reason"
        ),
        sa.ForeignKeyConstraint(
            ["invitation_id"],
            ["parent_invitations.invitation_id"],
        ),
        sa.ForeignKeyConstraint(
            ["requester_id"],
            ["accounts.account_id"],
        ),
        sa.PrimaryKeyConstraint("case_id"),
        sa.UniqueConstraint("invitation_id"),
        sa.UniqueConstraint("requester_id", "request_id", name="unique_child_review_request"),
    )
    op.create_index(
        op.f("ix_child_review_cases_requester_id"),
        "child_review_cases",
        ["requester_id"],
        unique=False,
    )
    op.create_table(
        "child_review_events",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=True),
        sa.Column("status", sa.String(length=16), nullable=False),
        sa.Column(
            "recorded_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("clock_timestamp()"),
            nullable=False,
        ),
        sa.CheckConstraint(
            "(request_id IS NOT NULL) = (status IN ('submitted','supplemented','appealed'))",
            name="review_event_origin",
        ),
        sa.CheckConstraint(
            "status IN ('submitted','needs_info','supplemented','returned','appealed','closed')",
            name="review_step",
        ),
        sa.CheckConstraint("version > 0", name="positive_review_version"),
        sa.ForeignKeyConstraint(
            ["case_id"],
            ["child_review_cases.case_id"],
        ),
        sa.PrimaryKeyConstraint("case_id", "version"),
        sa.UniqueConstraint("case_id", "request_id", name="unique_child_review_step"),
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_table("child_review_events")
    op.drop_index(op.f("ix_child_review_cases_requester_id"), table_name="child_review_cases")
    op.drop_table("child_review_cases")
