"""Oral history consent per clip."""

import sqlalchemy as sa
from alembic import op

revision = "0122"
down_revision = "0121"


def upgrade():
    op.create_table(
        "oral_history",
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("family", sa.Uuid(), primary_key=True),
        *(
            sa.Column(k, sa.Uuid(), nullable=False)
            for k in ("speaker", "editor", "owner", "organizer")
        ),
        sa.Column("state", sa.String(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("transfer", sa.Boolean(), nullable=False),
        sa.Column("museum", sa.Boolean(), nullable=False),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from oral_history)")):
        raise RuntimeError("不能降级已有口述史记录的库")
    op.drop_table("oral_history")
