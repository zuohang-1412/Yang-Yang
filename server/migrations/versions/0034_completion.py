import sqlalchemy as sa
from alembic import op

revision = "0034"
down_revision = "0033"


def upgrade():
    for field in ("sender_ms", "recipient_ms"):
        op.add_column(
            "assignments", sa.Column(field, sa.BigInteger, nullable=False, server_default="0")
        )


def downgrade():
    for field in ("sender_ms", "recipient_ms"):
        op.drop_column("assignments", field)
