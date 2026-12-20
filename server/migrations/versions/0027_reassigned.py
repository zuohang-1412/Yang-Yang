import sqlalchemy as sa
from alembic import op

revision = "0027"
down_revision = "0026"


def upgrade():
    op.add_column(
        "sms_challenges",
        sa.Column("reassigned", sa.Boolean(), nullable=False, server_default="false"),
    )


def downgrade():
    op.drop_column("sms_challenges", "reassigned")
