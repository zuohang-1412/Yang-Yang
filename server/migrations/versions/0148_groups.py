import sqlalchemy as sa
from alembic import op

revision = "0148"
down_revision = "0147"


def upgrade():
    op.add_column(
        "moderation_rooms", sa.Column("groups", sa.JSON, nullable=False, server_default="{}")
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM moderation_rooms)")):
        raise RuntimeError("存在治理、讨论或小组记录，不可降级")
    op.drop_column("moderation_rooms", "groups")
