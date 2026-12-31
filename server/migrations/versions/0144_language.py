"""Independent language course positions."""

import sqlalchemy as sa
from alembic import op

revision = "0144"
down_revision = "0143"


def upgrade():
    op.create_table(
        "language_courses",
        sa.Column("child", sa.Uuid(), primary_key=True),
        sa.Column("language", sa.String(), primary_key=True),
        sa.Column("textbook", sa.String(), primary_key=True),
        sa.Column("track", sa.String(), primary_key=True),
        sa.Column("payload", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM language_courses)")):
        raise RuntimeError("存在语言进度，不可降级")
    op.drop_table("language_courses")
