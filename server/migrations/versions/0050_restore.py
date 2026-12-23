import sqlalchemy as sa
from alembic import op

revision = "0050"
down_revision = "0049"


def upgrade():
    op.create_table(
        "restore_ticket",
        sa.Column("code", sa.String(), primary_key=True),
        sa.Column("archive", sa.UUID(), nullable=False),
        sa.Column("target", sa.UUID(), nullable=False),
        sa.Column("fingerprint", sa.String(), nullable=False),
        sa.Column("expires", sa.Integer(), nullable=False),
        sa.Column("approved", sa.Boolean(), nullable=False),
    )
    op.create_table(
        "restore_holder",
        sa.Column("owner", sa.String(), primary_key=True),
        sa.Column("opaque", sa.String(), primary_key=True),
        sa.Column("holder", sa.UUID(), nullable=False),
    )


def downgrade():
    op.drop_table("restore_holder")
    op.drop_table("restore_ticket")
