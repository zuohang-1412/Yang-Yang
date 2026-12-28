"""Private daily choices scoped to one partnership invitation."""

import sqlalchemy as sa
from alembic import op

revision = "0129"
down_revision = "0128"


def upgrade():
    op.create_table(
        "daily_choice",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("day", sa.String(10), primary_key=True),
        sa.Column("member", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("recipient", sa.Uuid(), nullable=False),
        sa.Column("answer", sa.LargeBinary(), nullable=False),
    )
    op.create_table(
        "question_access",
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("day", sa.String(10), nullable=False),
        sa.Column("actor", sa.Uuid(), nullable=False),
        sa.Column("action", sa.String(16), nullable=False),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text("select exists(select from daily_choice) or exists(select from question_access)")
    ):
        raise RuntimeError("已有双人问答记录，禁止降级")
    op.drop_table("question_access")
    op.drop_table("daily_choice")
