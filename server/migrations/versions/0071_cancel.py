import sqlalchemy as sa
from alembic import op

revision = "0071"
down_revision = "0070"


def upgrade():
    op.add_column(
        "capacity_orders",
        sa.Column("cancelled", sa.Boolean(), nullable=False, server_default=sa.false()),
    )


def downgrade():
    op.drop_column("capacity_orders", "cancelled")
