"""Shared lessons."""

import sqlalchemy as sa
from alembic import op

revision = "0107"
down_revision = "0106"


def upgrade():
    op.create_table(
        "lesson_packs",
        sa.Column("course", sa.Uuid(), primary_key=True),
        sa.Column(
            "relation",
            sa.Uuid(),
            sa.ForeignKey("partnerships.invitation_id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("data", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from lesson_packs)")):
        raise RuntimeError("不能丢失课次流水")
    op.drop_table("lesson_packs")
