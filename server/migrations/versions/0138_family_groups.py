"""Per-owner group membership and explicit individual grants."""

import sqlalchemy as sa
from alembic import op

revision = "0138"
down_revision = "0137"


def upgrade():
    op.create_table(
        "family_groups",
        sa.Column("family", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("side", sa.String(), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("readers", sa.JSON(), nullable=False),
        sa.Column("tickets", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM family_groups)")):
        raise RuntimeError("保留亲友分组及撤权版本")
    op.drop_table("family_groups")
