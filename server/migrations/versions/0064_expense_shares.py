import sqlalchemy as sa
from alembic import op

revision = "0064"
down_revision = "0063"


def upgrade():
    op.create_table(
        "expense_shares",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("member", sa.Uuid(), primary_key=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.ForeignKeyConstraint(["author", "operation"], ["expenses.author", "expenses.operation"]),
    )
    op.create_index("ix_expense_shares_member", "expense_shares", ["member"])


def downgrade():
    op.drop_table("expense_shares")
