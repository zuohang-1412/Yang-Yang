"""Independent migration selections."""

import sqlalchemy as sa
from alembic import op

revision = "0124"
down_revision = "0123"


def upgrade():
    op.create_table(
        "story_links",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("sender", sa.Uuid(), nullable=False),
        sa.Column("receiver", sa.Uuid()),
        sa.Column("sealed", sa.LargeBinary()),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from story_links)")):
        raise RuntimeError("不能降级已有迁机链接或撤回记录的库")
    op.drop_table("story_links")
