import sqlalchemy as sa
from alembic import op

revision = "0059"
down_revision = "0058"


def upgrade():
    op.create_table(
        "refunds",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("operation", sa.Uuid(), primary_key=True),
        sa.Column("original_author", sa.Uuid(), nullable=False),
        sa.Column("original_operation", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
        sa.Column("recorded", sa.String(), nullable=False),
        sa.ForeignKeyConstraint(
            ["original_author", "original_operation"], ["expenses.author", "expenses.operation"]
        ),
    )


def downgrade():
    op.drop_table("refunds")
