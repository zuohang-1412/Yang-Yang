import sqlalchemy as sa
from alembic import op

revision = "0036"
down_revision = "0035"


def upgrade():
    op.add_column(
        "assignments", sa.Column("history", sa.JSON(), nullable=False, server_default="[]")
    )


def downgrade():
    op.drop_column("assignments", "history")
