import sqlalchemy as sa
from alembic import op

revision = "0043"
down_revision = "0042"


def upgrade():
    op.create_table(
        "cloud_samples",
        sa.Column(
            "owner",
            sa.Uuid,
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("sample", sa.Integer, primary_key=True),
        sa.Column("size_bytes", sa.Integer, nullable=False),
        sa.Column("content", sa.String, nullable=False),
    )


def downgrade():
    op.drop_table("cloud_samples")
