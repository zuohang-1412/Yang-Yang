import sqlalchemy as sa
from alembic import op

revision = "0110"
down_revision = "0109"


def upgrade():
    op.add_column(
        "tooth_changes", sa.Column("event", sa.String(12), nullable=False, server_default="milk")
    )


def downgrade():
    op.execute("LOCK TABLE tooth_changes IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text("SELECT EXISTS (SELECT FROM tooth_changes WHERE event <> 'milk')")
    ):
        raise RuntimeError("仍有换牙记录")
    op.drop_column("tooth_changes", "event")
