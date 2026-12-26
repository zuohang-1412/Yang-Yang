import sqlalchemy as sa
from alembic import op

revision = "0096"
down_revision = "0095"


def upgrade():
    op.create_table(
        "family_stories",
        sa.Column("event", sa.Uuid(), primary_key=True),
        *[sa.Column(k, sa.Uuid(), nullable=False) for k in ("family", "child", "parent", "elder")],
        *[
            sa.Column(k, sa.String(), nullable=False)
            for k in ("ticket", "day", "parent_text", "elder_text")
        ],
        *[
            sa.Column(k, sa.Boolean(), nullable=False)
            for k in ("invited", "parent_shared", "elder_shared", "parent_closed", "elder_closed")
        ],
    )


def downgrade():
    op.drop_table("family_stories")
