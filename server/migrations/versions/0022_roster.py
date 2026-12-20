"""roster

Revision ID: 0022
Revises: 0021
Create Date: 2026-12-20 15:42:53.617402

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0022"
down_revision: str | Sequence[str] | None = "0021"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column("memberships", sa.Column("delegate_ref", sa.Uuid(), nullable=True))
    op.create_foreign_key(
        "fk_delegate", "memberships", "memberships", ["delegate_ref"], ["member_ref"]
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_constraint("fk_delegate", "memberships", type_="foreignkey")
    op.drop_column("memberships", "delegate_ref")
