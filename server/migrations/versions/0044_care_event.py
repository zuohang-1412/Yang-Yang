import sqlalchemy as sa
from alembic import op

revision = "0044"
down_revision = "0043"


def upgrade():
    op.add_column("care_samples", sa.Column("occurred_at", sa.DateTime(timezone=True)))


def downgrade():
    op.drop_column("care_samples", "occurred_at")
