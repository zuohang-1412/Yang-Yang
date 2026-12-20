import sqlalchemy as sa
from alembic import op

revision = "0024"
down_revision = "0023"


def upgrade():
    op.add_column("child_origins", sa.Column("handover", sa.JSON()))


def downgrade():
    op.drop_column("child_origins", "handover")
