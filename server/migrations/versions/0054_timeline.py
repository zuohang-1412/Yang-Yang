import sqlalchemy as sa
from alembic import op

revision = "0054"
down_revision = "0053"
tables = ("photo_grants", "video_grants", "couple_grants")


def upgrade():
    for table in tables:
        op.add_column(table, sa.Column("shared_at", sa.DateTime(timezone=True)))
    op.create_table(
        "gift_copies",
        sa.Column("id", sa.UUID(), primary_key=True),
        sa.Column(
            "owner",
            sa.UUID(),
            sa.ForeignKey("people.person_id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("title", sa.String(100), nullable=False),
        sa.Column("accepted_at", sa.DateTime(timezone=True)),
        sa.Column("removed_at", sa.DateTime(timezone=True)),
    )


def downgrade():
    op.drop_table("gift_copies")
    for table in tables:
        op.drop_column(table, "shared_at")
