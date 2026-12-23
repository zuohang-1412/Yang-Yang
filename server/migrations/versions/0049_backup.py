import sqlalchemy as sa
from alembic import op

revision = "0049"
down_revision = "0048"


def upgrade():
    op.create_table(
        "backup_archive",
        sa.Column("id", sa.UUID(), primary_key=True),
        sa.Column("owner", sa.String(), nullable=False),
        sa.Column("scope", sa.String(), nullable=False),
        sa.Column("session", sa.UUID(), nullable=False),
        sa.Column("digest", sa.String(), nullable=False),
        sa.Column("total", sa.Integer(), nullable=False),
        sa.Column("created", sa.Integer(), nullable=False),
        sa.Column("ready", sa.Boolean(), nullable=False),
    )
    op.create_table(
        "backup_block",
        sa.Column("archive", sa.UUID(), primary_key=True),
        sa.Column("part", sa.Integer(), primary_key=True),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
    )
    op.create_table(
        "backup_event",
        sa.Column("id", sa.UUID(), primary_key=True),
        sa.Column("archive", sa.UUID(), nullable=False),
        sa.Column("session", sa.UUID(), nullable=False),
        sa.Column("action", sa.String(), nullable=False),
        sa.Column("at", sa.Integer(), nullable=False),
    )


def downgrade():
    for table in ("event", "block", "archive"):
        op.drop_table("backup_" + table)
