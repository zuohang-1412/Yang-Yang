import sqlalchemy as sa
from alembic import op

revision = "0073"
down_revision = "0072"


def upgrade():
    op.add_column(
        "memberships", sa.Column("departures", sa.JSON(), nullable=False, server_default="{}")
    )


def downgrade():
    op.drop_column("memberships", "departures")
