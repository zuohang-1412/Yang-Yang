import sqlalchemy as sa
from alembic import op

revision = "0028"
down_revision = "0027"


def upgrade():
    op.add_column(
        "memberships",
        sa.Column("grants_name", sa.Boolean(), nullable=False, server_default="false"),
    )


def downgrade():
    op.drop_column("memberships", "grants_name")
