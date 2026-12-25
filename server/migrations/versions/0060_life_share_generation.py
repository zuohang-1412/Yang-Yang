import sqlalchemy as sa
from alembic import op

revision = "0060"
down_revision = "0059"


def upgrade():
    # An existing stop must still reject all pre-upgrade uploads (generation zero).
    op.add_column(
        "life_stops", sa.Column("generation", sa.Integer, nullable=False, server_default="1")
    )


def downgrade():
    op.drop_column("life_stops", "generation")
