import sqlalchemy as sa
from alembic import op

revision = "0035"
down_revision = "0034"


def upgrade():
    op.add_column(
        "assignments",
        sa.Column("completion_round", sa.BigInteger, nullable=False, server_default="1"),
    )


def downgrade():
    op.drop_column("assignments", "completion_round")
