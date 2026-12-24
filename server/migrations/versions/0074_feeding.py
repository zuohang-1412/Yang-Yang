import sqlalchemy as sa
from alembic import op

revision = "0074"
down_revision = "0073"


def upgrade():
    op.create_table(
        "feedings",
        sa.Column("id", sa.Uuid, primary_key=True),
        *(
            sa.Column(k, sa.Uuid, nullable=False)
            for k in ("family_id", "child_id", "author_id", "request_id")
        ),
        *(
            sa.Column(k, sa.String, nullable=False)
            for k in ("author", "target", "unit", "note", "feeder", "merged_into")
        ),
        *(
            sa.Column(k, sa.DateTime(timezone=True), nullable=False)
            for k in ("occurred", "recorded")
        ),
        sa.Column("amount", sa.Float, nullable=False),
        sa.UniqueConstraint("author_id", "request_id"),
    )
    op.create_index("ix_feedings_child_id", "feedings", ["child_id"])


def downgrade():
    op.drop_table("feedings")
