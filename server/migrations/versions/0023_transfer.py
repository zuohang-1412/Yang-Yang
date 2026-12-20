import sqlalchemy as sa
from alembic import op

revision = "0023"
down_revision = "0022"


def upgrade():
    op.add_column("child_origins", sa.Column("transfer", sa.JSON()))


def downgrade():
    op.drop_column("child_origins", "transfer")
