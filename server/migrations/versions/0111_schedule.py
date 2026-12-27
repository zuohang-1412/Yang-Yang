"""Personal timetables."""

import sqlalchemy as sa
from alembic import op

revision = "0111"
down_revision = "0110"


def upgrade():
    op.create_table(
        "personal_schedules",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("data", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text(
            "select exists(select from personal_schedules) or exists(select from lesson_packs where data->'plans' is not null)"
        )
    ):
        raise RuntimeError("不能丢失课表")
    op.drop_table("personal_schedules")
