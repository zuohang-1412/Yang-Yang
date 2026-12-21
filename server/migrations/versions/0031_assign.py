import sqlalchemy as sa
from alembic import op

revision = "0031"
down_revision = "0030"


def upgrade():
    op.create_table(
        "assignments",
        sa.Column("request_id", sa.Uuid, primary_key=True),
        sa.Column("author", sa.Uuid, nullable=False),
        sa.Column("todo", sa.Uuid, nullable=False),
        *[
            sa.Column(
                key,
                sa.Uuid,
                sa.ForeignKey("memberships.member_ref", ondelete="CASCADE"),
                nullable=False,
            )
            for key in ("sender", "recipient")
        ],
        sa.Column("title", sa.String, nullable=False),
        sa.Column("accepted", sa.Boolean, nullable=False),
        sa.UniqueConstraint("author", "todo", name="uq_assignment"),
    )


def downgrade():
    op.drop_table("assignments")
