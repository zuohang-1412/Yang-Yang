import sqlalchemy as sa
from alembic import op

revision = "0055"
down_revision = "0054"


def upgrade():
    op.add_column("gift_copies", sa.Column("body", sa.Text()))
    op.add_column("gift_copies", sa.Column("byline", sa.String(100)))
    op.add_column("gift_copies", sa.Column("subjects", sa.JSON()))
    op.add_column("gift_copies", sa.Column("exporters", sa.JSON()))


def downgrade():
    for name in ("exporters", "subjects", "byline", "body"):
        op.drop_column("gift_copies", name)
