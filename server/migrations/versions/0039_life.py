import sqlalchemy as sa
from alembic import op

revision = "0039"
down_revision = "0038"


def upgrade():
    op.create_table(
        "life_copies",
        *[
            sa.Column(
                name,
                sa.Uuid(),
                sa.ForeignKey("memberships.member_ref", ondelete="CASCADE"),
                primary_key=True,
            )
            for name in ("sender", "recipient")
        ],
        sa.Column("record", sa.Uuid(), primary_key=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("content", sa.String(), nullable=False),
    )


def downgrade():
    op.drop_table("life_copies")
