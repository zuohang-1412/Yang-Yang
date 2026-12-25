import sqlalchemy as sa
from alembic import op

revision = "0084"
down_revision = "0083"


def upgrade():
    op.add_column("care_grants", sa.Column("taken_at", sa.DateTime(timezone=True)))
    op.add_column("care_grants", sa.Column("history_from", sa.DateTime(timezone=True)))


def downgrade():
    op.execute("LOCK TABLE care_grants IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text(
            "SELECT EXISTS (SELECT FROM care_grants WHERE history_from IS NOT NULL OR taken_at IS NOT NULL)"
        )
    ):
        raise RuntimeError("已有换班邀请，拒绝降级")
    op.drop_column("care_grants", "taken_at")
    op.drop_column("care_grants", "history_from")
