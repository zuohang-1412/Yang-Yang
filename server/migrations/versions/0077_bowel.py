import sqlalchemy as sa
from alembic import op

revision = "0077"
down_revision = "0076"


def upgrade():
    op.create_table(
        "bowel_records",
        sa.Column("id", sa.Uuid, primary_key=True),
        sa.Column("family_id", sa.Uuid),
        *[sa.Column(k, sa.Uuid, nullable=False) for k in ("child_id", "author_id", "request_id")],
        *[sa.Column(k, sa.String, nullable=False) for k in ("target", "note", "author")],
        *[
            sa.Column(k, sa.DateTime(timezone=True), nullable=False)
            for k in ("occurred", "recorded")
        ],
        sa.UniqueConstraint("author_id", "request_id"),
    )


def downgrade():
    op.execute("LOCK TABLE bowel_records IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM bowel_records)")):
        raise RuntimeError("已有排便记录，拒绝降级")
    op.drop_table("bowel_records")
