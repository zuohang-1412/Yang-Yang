import sqlalchemy as sa
from alembic import op

revision = "0033"
down_revision = "0032"


def upgrade():
    op.add_column(
        "assignments", sa.Column("revision", sa.BigInteger, nullable=False, server_default="0")
    )
    op.execute("UPDATE assignments SET revision=1 WHERE due_ms<>0")


def downgrade():
    op.drop_column("assignments", "revision")
