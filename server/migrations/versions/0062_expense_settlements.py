import sqlalchemy as sa
from alembic import op

revision = "0062"
down_revision = "0061"


def upgrade():
    op.create_table(
        "expense_settlements",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
    )
    op.create_index("ix_expense_settlements_relation", "expense_settlements", ["relation"])


def downgrade():
    op.drop_table("expense_settlements")
