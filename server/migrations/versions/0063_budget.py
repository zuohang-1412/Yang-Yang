import sqlalchemy as sa
from alembic import op

revision = "0063"
down_revision = "0062"


def upgrade():
    op.create_table(
        "budget_events",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("operation", sa.Uuid(), nullable=False),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("payload", sa.JSON(), nullable=False),
        sa.UniqueConstraint("author", "operation"),
    )
    op.create_index("ix_budget_events_relation", "budget_events", ["relation"])


def downgrade():
    op.drop_table("budget_events")
