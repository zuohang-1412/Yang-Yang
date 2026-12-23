import sqlalchemy as sa
from alembic import op

revision = "0066"
down_revision = "0065"


def upgrade():
    op.create_table(
        "purchase_receipts",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("receiver", sa.Uuid(), nullable=False),
        sa.Column("intent", sa.Uuid(), nullable=False, unique=True),
        sa.Column("side", sa.String(), nullable=False),
        sa.Column("split", sa.Boolean(), nullable=False),
        sa.Column("applied", sa.Boolean(), nullable=False),
        sa.ForeignKeyConstraint(["author", "operation"], ["expenses.author", "expenses.operation"]),
        sa.UniqueConstraint("request_id", "side"),
    )


def downgrade():
    op.drop_table("purchase_receipts")
