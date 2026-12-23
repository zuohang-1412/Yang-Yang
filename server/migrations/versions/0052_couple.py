import sqlalchemy as sa
from alembic import op

revision = "0052"
down_revision = "0051"


def upgrade():
    op.create_table(
        "couple_grants",
        sa.Column("asset", sa.UUID(), primary_key=True),
        sa.Column("family", sa.UUID(), nullable=False),
        sa.Column("relation", sa.UUID(), nullable=False),
        sa.Column("sender", sa.UUID(), nullable=False),
        sa.Column("recipient", sa.UUID(), nullable=False),
        sa.Column("device", sa.UUID(), nullable=False),
        sa.Column("target", sa.UUID(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("access", sa.Text(), nullable=False),
        sa.Column("digest", sa.Text(), nullable=False),
        sa.Column("size", sa.Integer(), nullable=False),
        sa.Column("preview", sa.LargeBinary(), nullable=False),
        sa.Column("original", sa.LargeBinary(), nullable=False),
    )

    op.create_table(
        "couple_retries",
        sa.Column("request_id", sa.UUID(), primary_key=True),
        sa.Column("asset", sa.UUID(), sa.ForeignKey("couple_grants.asset"), nullable=False),
    )


def downgrade():
    op.drop_table("couple_retries")
    op.drop_table("couple_grants")
