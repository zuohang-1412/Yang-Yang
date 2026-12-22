import sqlalchemy as sa
from alembic import op

revision = "0046"
down_revision = "0045"


def upgrade():
    op.add_column(
        "memberships", sa.Column("calendar", sa.JSON(), nullable=False, server_default="{}")
    )


def downgrade():
    op.drop_column("memberships", "calendar")
