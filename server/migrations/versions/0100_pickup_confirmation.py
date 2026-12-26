"""Keep the first confirmation on the locked arrangement."""

import sqlalchemy as sa
from alembic import op

revision = "0100"
down_revision = "0099"


def upgrade():
    op.add_column("pickups", sa.Column("confirmed_at", sa.DateTime(timezone=True)))
    op.add_column("pickups", sa.Column("confirmer", sa.Uuid()))
    op.add_column("pickups", sa.Column("confirmed_by", sa.Text()))


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from pickups)")):
        raise RuntimeError("不能丢失接送记录")
    for column in ("confirmed_by", "confirmer", "confirmed_at"):
        op.drop_column("pickups", column)
