"""A single date per partnership wish."""

import sqlalchemy as sa
from alembic import op

revision = "0130"
down_revision = "0129"


def upgrade():
    op.create_table(
        "couple_wish",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("peer", sa.Uuid(), nullable=False),
        sa.Column("sealed", sa.LargeBinary(), nullable=False),
        sa.Column("planned", sa.String(), nullable=False),
        sa.Column("done", sa.String(), nullable=False),
        sa.Column("proposed_by", sa.Uuid()),
        *(
            sa.Column(name, sa.Integer(), nullable=False)
            for name in (
                "revision",
                "author_revision",
                "peer_revision",
                "author_version",
                "peer_version",
            )
        ),
        sa.Column("author_story", sa.Uuid()),
        sa.Column("peer_story", sa.Uuid()),
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text(
            "select exists(select from couple_wish) or exists(select from question_access where action like 'wish%')"
        )
    ):
        raise RuntimeError("已有心愿或审计，禁止降级")
    op.drop_table("couple_wish")
