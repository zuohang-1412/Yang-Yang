import sqlalchemy as sa
from alembic import op

revision = "0087"
down_revision = "0086"


def upgrade():
    op.create_table(
        "sleep_notes",
        sa.Column("actor", sa.Uuid(), primary_key=True),
        sa.Column("request_id", sa.Uuid(), primary_key=True),
        sa.Column(
            "sleep_id", sa.Uuid(), sa.ForeignKey("sleep_starts.id"), nullable=False, index=True
        ),
        sa.Column("author", sa.String(), nullable=False),
        sa.Column("target", sa.String(), nullable=False),
        sa.Column("occurred", sa.DateTime(timezone=True), nullable=False),
        sa.Column("resumed", sa.DateTime(timezone=True)),
        sa.Column("recorded", sa.DateTime(timezone=True), nullable=False),
    )


def downgrade():
    op.execute("LOCK TABLE sleep_notes IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM sleep_notes)")):
        raise RuntimeError("已有夜醒或结束冲突，拒绝降级")
    op.drop_table("sleep_notes")
