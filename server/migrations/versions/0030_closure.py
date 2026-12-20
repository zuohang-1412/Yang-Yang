import sqlalchemy as sa
from alembic import op

revision = "0030"
down_revision = "0029"


def upgrade():
    op.add_column("accounts", sa.Column("closure_requested_at", sa.DateTime(timezone=True)))


def downgrade():
    op.drop_column("accounts", "closure_requested_at")
