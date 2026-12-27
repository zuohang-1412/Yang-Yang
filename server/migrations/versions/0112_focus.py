"""Private study clocks."""

import sqlalchemy as sa
from alembic import op

revision = "0112"
down_revision = "0111"


def upgrade():
    op.create_table(
        "study_clocks",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("data", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from study_clocks)")):
        raise RuntimeError("不能丢失专注记录")
    op.drop_table("study_clocks")
