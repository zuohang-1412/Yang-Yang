import sqlalchemy as sa
from alembic import op

revision = "0045"
down_revision = "0044"


def upgrade():
    op.add_column(
        "growth_entries", sa.Column("fact", sa.String(64), nullable=False, server_default="")
    )
    op.create_table(
        "growth_shares",
        sa.Column("reader", sa.Uuid(), sa.ForeignKey("accounts.account_id"), primary_key=True),
        sa.Column(
            "entry_id", sa.Uuid(), sa.ForeignKey("growth_entries.entry_id"), primary_key=True
        ),
        sa.Column("target", sa.Uuid(), sa.ForeignKey("memberships.member_ref"), primary_key=True),
        sa.Column("audience", sa.String(64), nullable=False),
        sa.Column("last_ticket", sa.String(110), nullable=False),
        sa.Column("generation", sa.Integer(), nullable=False),
        sa.Column("active", sa.Boolean(), nullable=False),
    )


def downgrade():
    op.drop_column("growth_entries", "fact")
    op.drop_table("growth_shares")
