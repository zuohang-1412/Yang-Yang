import sqlalchemy as sa
from alembic import op

revision = "0086"
down_revision = "0085"


def upgrade():
    op.alter_column("care_grants", "link_invitation_id", nullable=True)
    op.add_column("care_grants", sa.Column("manager_ref", sa.Uuid()))
    op.add_column("care_grants", sa.Column("code_hash", sa.String(64), unique=True))
    op.create_check_constraint(
        "care_identity",
        "care_grants",
        "(link_invitation_id IS NULL) = (manager_ref IS NOT NULL) AND (code_hash IS NULL OR manager_ref IS NOT NULL)",
    )


def downgrade():
    op.execute("LOCK TABLE care_grants IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(
        sa.text("SELECT EXISTS (SELECT FROM care_grants WHERE manager_ref IS NOT NULL)")
    ):
        raise RuntimeError("已有临时照护，拒绝降级")
    op.drop_constraint("care_identity", "care_grants")
    op.drop_column("care_grants", "code_hash")
    op.drop_column("care_grants", "manager_ref")
    op.alter_column("care_grants", "link_invitation_id", nullable=False)
