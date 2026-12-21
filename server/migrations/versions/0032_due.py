import sqlalchemy as sa
from alembic import op

revision = "0032"
down_revision = "0031"


def upgrade():
    op.add_column(
        "assignments", sa.Column("due_ms", sa.BigInteger, nullable=False, server_default="0")
    )


def downgrade():
    op.drop_column("assignments", "due_ms")
