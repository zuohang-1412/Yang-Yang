"""Keep the original time until the assignee agrees."""

import sqlalchemy as sa
from alembic import op

revision = "0104"
down_revision = "0103"


def upgrade():
    op.add_column("pickups", sa.Column("proposed", sa.DateTime(timezone=True)))


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from pickups)")):
        raise RuntimeError("不能丢失接送记录")
    op.drop_column("pickups", "proposed")
