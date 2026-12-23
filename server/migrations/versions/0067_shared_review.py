import sqlalchemy as sa
from alembic import op

revision = "0067"
down_revision = "0066"


def upgrade():
    op.add_column(
        "assignments", sa.Column("choices", sa.JSON(), nullable=False, server_default="{}")
    )
    op.create_table(
        "course_notes",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("remaining", sa.Integer(), nullable=False),
    )


def downgrade():
    op.drop_table("course_notes")
    op.drop_column("assignments", "choices")
