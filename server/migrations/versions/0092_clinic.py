import sqlalchemy as sa
from alembic import op

revision = "0092"
down_revision = "0091"


def upgrade():
    op.create_table(
        "clinic_changes",
        sa.Column(
            "member_ref", sa.Uuid(), sa.ForeignKey("memberships.member_ref"), primary_key=True
        ),
        sa.Column("revision", sa.Integer(), primary_key=True),
        sa.Column("author", sa.Uuid(), sa.ForeignKey("accounts.account_id"), nullable=False),
        sa.Column("operation", sa.Uuid(), nullable=False),
        sa.Column("day", sa.Date()),
        sa.UniqueConstraint("author", "operation"),
    )


def downgrade():
    op.execute("LOCK TABLE clinic_changes IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM clinic_changes)")):
        raise RuntimeError("仍有门诊约定变更记录")
    op.drop_table("clinic_changes")
