import sqlalchemy as sa
from alembic import op

revision = "0060"
down_revision = "0059"


def upgrade():
    op.create_table(
        "expense_reviews",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("mine", sa.Uuid(), nullable=False),
        sa.Column("peer", sa.Uuid(), nullable=False),
        sa.Column("other", sa.Uuid(), nullable=False),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
        sa.ForeignKeyConstraint(["author", "mine"], ["expenses.author", "expenses.operation"]),
        sa.ForeignKeyConstraint(["peer", "other"], ["expenses.author", "expenses.operation"]),
    )
    op.create_index("ix_expense_reviews_relation", "expense_reviews", ["relation"])


def downgrade():
    op.drop_table("expense_reviews")
