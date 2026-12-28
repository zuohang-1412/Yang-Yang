"""One optional shared sticker per invitation."""

import sqlalchemy as sa
from alembic import op

revision = "0132"
down_revision = "0131"


def upgrade():
    op.create_table(
        "seedling",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("first", sa.String(), nullable=False),
        sa.Column("second", sa.String(), nullable=False),
        sa.Column("decorated", sa.Boolean(), nullable=False),
        sa.Column("first_revision", sa.Integer(), nullable=False),
        sa.Column("second_revision", sa.Integer(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from seedling)")):
        raise RuntimeError("保留共同养苗记录")
    op.drop_table("seedling")
