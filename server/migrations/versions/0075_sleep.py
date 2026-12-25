import sqlalchemy as sa
from alembic import op

revision = "0075"
down_revision = "0074"


def upgrade():
    op.create_table(
        "sleep_starts",
        sa.Column("id", sa.Uuid, primary_key=True),
        *(
            sa.Column(k, sa.Uuid, nullable=False)
            for k in ("family_id", "child_id", "author_id", "request_id")
        ),
        *(sa.Column(k, sa.String, nullable=False) for k in ("author", "target")),
        *(
            sa.Column(k, sa.DateTime(timezone=True), nullable=False)
            for k in ("occurred", "recorded")
        ),
        sa.UniqueConstraint("child_id"),
        sa.UniqueConstraint("author_id", "request_id"),
    )


def downgrade():
    op.drop_table("sleep_starts")
