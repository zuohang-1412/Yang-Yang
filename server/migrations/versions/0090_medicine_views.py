import sqlalchemy as sa
from alembic import op

revision = "0090"
down_revision = "0089"


def upgrade():
    op.create_table(
        "medicine_views",
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), nullable=False),
        sa.Column("source", sa.Uuid(), nullable=False),
        sa.Column("batch", sa.Uuid(), nullable=False),
        sa.Column(
            "reader",
            sa.Uuid(),
            sa.ForeignKey("memberships.member_ref", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column(
            "device",
            sa.Uuid(),
            sa.ForeignKey("device_sessions.scope_id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.ForeignKeyConstraint(
            ["owner", "batch"], ["medicine_intakes.owner", "medicine_intakes.request"]
        ),
        sa.ForeignKeyConstraint(
            ["owner", "source"],
            ["cabinet_access.owner", "cabinet_access.scope"],
            ondelete="CASCADE",
        ),
        sa.ForeignKeyConstraint(["source"], ["device_sessions.scope_id"], ondelete="CASCADE"),
        sa.UniqueConstraint("owner", "batch", "device"),
        sa.CheckConstraint("owner <> reader"),
    )


def downgrade():
    op.execute("LOCK TABLE medicine_views IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM medicine_views)")):
        raise RuntimeError("仍有药箱授权")
    op.drop_table("medicine_views")
