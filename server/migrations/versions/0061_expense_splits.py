import sqlalchemy as sa
from alembic import op

revision = "0061"
down_revision = "0060"


def upgrade():
    op.create_table(
        "expense_splits",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
    )
    op.create_index("ix_expense_splits_relation", "expense_splits", ["relation"])


def downgrade():
    op.drop_table("expense_splits")
