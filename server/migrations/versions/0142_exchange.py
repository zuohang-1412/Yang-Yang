"""Gift exchange payload."""

import sqlalchemy as sa
from alembic import op

revision = "0142"
down_revision = "0141"


def upgrade():
    op.create_table(
        "exchange_shares",
        sa.Column("grant_id", sa.Uuid(), primary_key=True),
        sa.Column("payload", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM exchange_shares)")):
        raise RuntimeError("存在礼金共享记录，不可降级")
    op.drop_table("exchange_shares")
