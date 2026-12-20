import sqlalchemy as sa
from alembic import op

revision = "0025"
down_revision = "0024"

fields = ("first_stopped", "second_stopped", "ended_at")


def upgrade():
    for field in fields:
        op.add_column("partnerships", sa.Column(field, sa.DateTime(timezone=True)))


def downgrade():
    if op.get_bind().scalar(
        sa.text(
            "SELECT EXISTS (SELECT FROM partnerships WHERE first_stopped IS NOT NULL OR second_stopped IS NOT NULL OR ended_at IS NOT NULL)"
        )
    ):
        raise RuntimeError("不能回滚已撤销的授权")
    for field in fields:
        op.drop_column("partnerships", field)
