import sqlalchemy as sa
from alembic import op

revision = "0069"
down_revision = "0068"


def upgrade():
    op.add_column(
        "capacity_orders", sa.Column("shares", sa.JSON(), nullable=False, server_default="{}")
    )


def downgrade():
    op.drop_column("capacity_orders", "shares")
