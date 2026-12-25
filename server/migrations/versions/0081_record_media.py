import sqlalchemy as sa
from alembic import op

revision = "0081"
down_revision = "0080"
tables = ("photo_grants", "video_grants")


def upgrade():
    # Legacy uploads are independent. Identical media may belong to different stories.
    for table in tables:
        op.add_column(table, sa.Column("record", sa.Uuid()))
        op.add_column(table, sa.Column("record_time", sa.String(40)))


def downgrade():
    for table in tables:
        op.drop_column(table, "record_time")
        op.drop_column(table, "record")
