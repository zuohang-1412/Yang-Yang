import sqlalchemy as sa
from alembic import op

revision = "0088"
down_revision = "0087"


def upgrade():
    op.create_table(
        "cabinet_access",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("memberships.member_ref", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("scope", sa.Uuid(), primary_key=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("roster", sa.Integer(), nullable=False),
        sa.Column("enabled", sa.Boolean(), nullable=False),
    )
    op.create_table(
        "medicine_intakes",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("request", sa.Uuid(), primary_key=True),
        sa.Column("payload", sa.String(), nullable=False),
    )


def downgrade():
    op.execute("LOCK TABLE medicine_intakes, cabinet_access IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text(
            "SELECT EXISTS (SELECT FROM medicine_intakes) OR EXISTS (SELECT FROM cabinet_access)"
        )
    ):
        raise RuntimeError("药箱已有记录")
    op.drop_table("medicine_intakes")
    op.drop_table("cabinet_access")
