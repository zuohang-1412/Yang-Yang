import sqlalchemy as sa
from alembic import op

revision = "0147"
down_revision = "0146"


def upgrade():
    op.add_column(
        "moderation_rooms", sa.Column("discussion", sa.JSON, nullable=False, server_default="{}")
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM moderation_rooms)")):
        raise RuntimeError("存在治理或讨论记录，不可降级")
    op.drop_column("moderation_rooms", "discussion")
