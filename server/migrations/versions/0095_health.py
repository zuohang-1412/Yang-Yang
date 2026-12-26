import sqlalchemy as sa
from alembic import op

revision = "0095"
down_revision = "0094"


def upgrade():
    op.create_table(
        "health_grants",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("recipient", sa.Uuid(), primary_key=True),
        sa.Column("category", sa.String(), primary_key=True),
        sa.Column("right", sa.String(), primary_key=True),
        sa.Column("until_at", sa.DateTime(timezone=True), nullable=False),
    )
    op.create_table(
        "health_notes",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("owner", sa.Uuid(), nullable=False),
        *[
            sa.Column(k, sa.String(), nullable=False)
            for k in ("category", "author", "value", "unit")
        ],
        sa.Column("recorded", sa.DateTime(timezone=True), nullable=False),
    )


def downgrade():
    op.drop_table("health_notes")
    op.drop_table("health_grants")
