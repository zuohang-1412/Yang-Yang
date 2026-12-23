import sqlalchemy as sa
from alembic import op

revision = "0065"
down_revision = "0064"


def upgrade():
    op.add_column(
        "assignments", sa.Column("purchase", sa.JSON(), nullable=False, server_default="{}")
    )


def downgrade():
    op.drop_column("assignments", "purchase")
