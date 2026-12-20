import sqlalchemy as sa
from alembic import op

revision = "0029"
down_revision = "0028"


def upgrade():
    op.add_column(
        "memberships",
        sa.Column("sample", sa.JSON(), nullable=False, server_default="{}"),
    )


def downgrade():
    op.drop_column("memberships", "sample")
