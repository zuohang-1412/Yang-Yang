import sqlalchemy as sa
from alembic import op

revision = "0056"
down_revision = "0055"


def upgrade():
    op.create_table(
        "wedding_votes",
        sa.Column(
            "relation",
            sa.Uuid(),
            sa.ForeignKey("partner_invitations.invitation_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("voter", sa.Uuid(), primary_key=True),
        sa.Column("day", sa.String(10), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
    )


def downgrade():
    op.drop_table("wedding_votes")
