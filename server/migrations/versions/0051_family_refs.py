import sqlalchemy as sa
from alembic import op

revision = "0051"
down_revision = "0050"


def upgrade():
    op.create_table(
        "life_restore",
        sa.Column(
            "session",
            sa.UUID(),
            sa.ForeignKey("device_sessions.scope_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("arrival", sa.BigInteger(), primary_key=True),
        sa.Column("generation", sa.Integer(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
    )


def downgrade():
    op.drop_table("life_restore")
