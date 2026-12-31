import sqlalchemy as sa
from alembic import op

revision = "0146"
down_revision = "0145"


def upgrade():
    op.create_table(
        "moderation_rooms",
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("items", sa.JSON, nullable=False),
        sa.Column("roster", sa.JSON, nullable=False),
        sa.Column("events", sa.JSON, nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM moderation_rooms)")):
        raise RuntimeError("存在治理记录，不可降级")
    op.drop_table("moderation_rooms")
