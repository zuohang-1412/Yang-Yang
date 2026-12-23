import sqlalchemy as sa
from alembic import op

revision = "0068"
down_revision = "0067"


def upgrade():
    op.create_table(
        "capacity_orders",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("number", sa.Integer(), primary_key=True),
        sa.Column("receipt", sa.String(36), nullable=False, unique=True),
        sa.Column("extra", sa.Integer(), nullable=False),
        sa.Column("months", sa.Integer(), nullable=False),
        sa.Column("cents", sa.Integer(), nullable=False),
        sa.Column("started", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires", sa.DateTime(timezone=True), nullable=False),
    )


def downgrade():
    op.drop_table("capacity_orders")
