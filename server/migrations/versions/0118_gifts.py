"""Store transfer decisions separately from originals."""

import sqlalchemy as sa
from alembic import op

revision = "0118"
down_revision = "0117"


def upgrade():
    op.create_table(
        "gift_permissions",
        sa.Column("digest", sa.String(64), primary_key=True),
        sa.Column("family", sa.Uuid(), primary_key=True),
        sa.Column("recipient", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("details", sa.JSON(), nullable=False),
        sa.Column("votes", sa.JSON(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from gift_permissions)")):
        raise RuntimeError("不能降级已有转交核对或撤回记录的库")
    op.drop_table("gift_permissions")
