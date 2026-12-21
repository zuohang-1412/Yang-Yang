import sqlalchemy as sa
from alembic import op

revision = "0037"
down_revision = "0036"


def upgrade():
    op.add_column(
        "assignments", sa.Column("deleted_ms", sa.BigInteger(), nullable=False, server_default="0")
    )


def downgrade():
    op.drop_column("assignments", "deleted_ms")
