import sqlalchemy as sa
from alembic import op

revision = "0085"
down_revision = "0084"


def upgrade():
    op.add_column("care_grants", sa.Column("checklist", sa.Text()))


def downgrade():
    op.execute("LOCK TABLE care_grants IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text("SELECT EXISTS (SELECT FROM care_grants WHERE checklist IS NOT NULL)")
    ):
        raise RuntimeError("已有交班清单，拒绝降级")
    op.drop_column("care_grants", "checklist")
