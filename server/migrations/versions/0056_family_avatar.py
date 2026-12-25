import sqlalchemy as sa
from alembic import op

revision = "0056"
down_revision = "0055"


def upgrade():
    op.add_column("people", sa.Column("family_avatar", sa.String(10)))


def downgrade():
    op.drop_column("people", "family_avatar")
