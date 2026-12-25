import sqlalchemy as sa
from alembic import op

revision = "0083"
down_revision = "0082"


def upgrade():
    op.create_table(
        "medication_shares",
        sa.Column("id", sa.Uuid, primary_key=True),
        sa.Column("author_id", sa.Uuid, primary_key=True),
        sa.Column("family_id", sa.Uuid, nullable=False),
        sa.Column("child_id", sa.Uuid, nullable=False),
        sa.Column("target", sa.String, nullable=False),
        sa.Column("author", sa.String, nullable=False),
        sa.Column("name", sa.String),
        *(sa.Column(k, sa.DateTime(timezone=True)) for k in ("occurred", "confirmed", "withdrawn")),
    )


def downgrade():
    op.execute("LOCK TABLE medication_shares IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM medication_shares)")):
        raise RuntimeError("已有同步用药或撤销编号，拒绝降级")
    op.drop_table("medication_shares")
