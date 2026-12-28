"""Private partner notes and withdrawal tombstones."""

import sqlalchemy as sa
from alembic import op

revision = "0131"
down_revision = "0130"


def upgrade():
    op.create_table(
        "couple_note",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("ref", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("peer", sa.Uuid(), nullable=False),
        sa.Column("reply", sa.Uuid()),
        sa.Column("voice", sa.LargeBinary()),
        sa.Column("sealed", sa.LargeBinary()),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )


def downgrade():
    if op.get_bind().scalar(
        sa.text(
            "select exists(select from couple_note) or exists(select from question_access where action like 'note%')"
        )
    ):
        raise RuntimeError("已有双人留言或审计，禁止降级")
    op.drop_table("couple_note")
