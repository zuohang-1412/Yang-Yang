import sqlalchemy as sa
from alembic import op

revision = "0040"
down_revision = "0039"


def upgrade():
    op.create_table(
        "life_stops",
        sa.Column("author", sa.Uuid(), primary_key=True),
        sa.Column("record", sa.Uuid(), primary_key=True),
    )


def downgrade():
    op.drop_table("life_stops")
