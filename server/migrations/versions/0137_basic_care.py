"""Default daily care belongs to one confirmed child/elder relationship."""

import sqlalchemy as sa
from alembic import op

revision = "0137"
down_revision = "0136"


def upgrade():
    op.add_column(
        "elder_links",
        sa.Column("basic_enabled", sa.Boolean(), server_default="true", nullable=False),
    )
    op.add_column(
        "elder_links", sa.Column("basic_revision", sa.Integer(), server_default="0", nullable=False)
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text("SELECT EXISTS (SELECT FROM elder_links WHERE basic_revision > 0)")
    ):
        raise RuntimeError("保留家长已修改的照护设置")
    op.drop_column("elder_links", "basic_enabled")
    op.drop_column("elder_links", "basic_revision")
