import sqlalchemy as sa
from alembic import op

revision = "0042"
down_revision = "0041"


def upgrade():
    op.add_column(
        "device_sessions",
        sa.Column(
            "scope_id",
            sa.Uuid,
            nullable=False,
            unique=True,
            server_default=sa.text("gen_random_uuid()"),
        ),
    )
    op.add_column("life_copies", sa.Column("arrival", sa.BigInteger, sa.Identity(), nullable=False))
    op.create_table(
        "life_access",
        sa.Column(
            "session",
            sa.Uuid,
            sa.ForeignKey("device_sessions.scope_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column(
            "member",
            sa.Uuid,
            sa.ForeignKey("memberships.member_ref", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("revision", sa.Integer, nullable=False),
        sa.Column("generation", sa.Integer, nullable=False),
        sa.Column("after", sa.BigInteger, nullable=True),
    )


def downgrade():
    op.drop_table("life_access")
    op.drop_column("life_copies", "arrival")
    op.drop_column("device_sessions", "scope_id")
