import sqlalchemy as sa
from alembic import op

revision = "0041"
down_revision = "0040"


def upgrade():
    op.add_column(
        "device_sessions",
        sa.Column("trusted", sa.Boolean(), nullable=False, server_default=sa.false()),
    )
    op.add_column("device_sessions", sa.Column("pair_code", sa.String(12), unique=True))
    op.execute(
        "UPDATE device_sessions SET pair_code = left(replace(gen_random_uuid()::text, '-', ''), 12)"
    )


def downgrade():
    op.drop_column("device_sessions", "pair_code")
    op.drop_column("device_sessions", "trusted")
