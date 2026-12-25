import sqlalchemy as sa
from alembic import op

revision = "0093"
down_revision = "0092"


def upgrade():
    op.create_table(
        "tooth_changes",
        sa.Column(
            "member_ref", sa.Uuid(), sa.ForeignKey("memberships.member_ref"), primary_key=True
        ),
        sa.Column("revision", sa.Integer(), primary_key=True),
        sa.Column("author", sa.Uuid(), sa.ForeignKey("accounts.account_id"), nullable=False),
        sa.Column("operation", sa.Uuid(), nullable=False),
        sa.Column("source", sa.String(3), nullable=False),
        sa.Column("position", sa.String(3), nullable=False),
        sa.Column("day", sa.Date(), nullable=False),
        sa.UniqueConstraint("author", "operation"),
    )


def downgrade():
    op.execute("LOCK TABLE tooth_changes IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM tooth_changes)")):
        raise RuntimeError("仍有乳牙变更记录")
    op.drop_table("tooth_changes")
