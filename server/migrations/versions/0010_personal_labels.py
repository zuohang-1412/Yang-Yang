"""personal_labels

Revision ID: 0010
Revises: 0009
Create Date: 2026-12-20 03:20:51.904005

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0010"
down_revision: str | Sequence[str] | None = "0009"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "member_labels",
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("viewer_id", sa.Uuid(), nullable=False),
        sa.Column("target_id", sa.Uuid(), nullable=False),
        sa.Column("label", sa.String(length=24), nullable=False),
        sa.CheckConstraint("length(trim(label))>0", name="nonempty_personal_label"),
        sa.CheckConstraint("viewer_id <> target_id", name="label_for_another_member"),
        sa.ForeignKeyConstraint(
            ["family_id", "target_id"],
            ["memberships.family_id", "memberships.person_id"],
            ondelete="CASCADE",
        ),
        sa.ForeignKeyConstraint(
            ["family_id", "viewer_id"],
            ["memberships.family_id", "memberships.person_id"],
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("family_id", "viewer_id", "target_id"),
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_table("member_labels")
