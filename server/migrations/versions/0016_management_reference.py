"""management_reference

Revision ID: 0016
Revises: 0015
Create Date: 2026-12-20 06:00:34.686482

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0016"
down_revision: str | Sequence[str] | None = "0015"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column(
        "child_managers",
        sa.Column(
            "authorization_ref",
            sa.Uuid(),
            server_default=sa.text("gen_random_uuid()"),
            nullable=False,
        ),
    )
    op.create_unique_constraint(
        "unique_management_authorization", "child_managers", ["authorization_ref"]
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_constraint("unique_management_authorization", "child_managers", type_="unique")
    op.drop_column("child_managers", "authorization_ref")
