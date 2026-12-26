"""Private artwork originals."""

import sqlalchemy as sa
from alembic import op

revision = "0102"
down_revision = "0101"


def upgrade():
    op.create_table(
        "artworks",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("id", sa.Uuid(), primary_key=True),
        *(sa.Column(k, sa.Uuid(), nullable=False) for k in ("family", "child", "authorization")),
        *(
            sa.Column(k, sa.Text(), nullable=False)
            for k in ("artist", "recorder", "created", "words", "original")
        ),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from artworks)")):
        raise RuntimeError("不能丢失作品或删除标记")
    op.drop_table("artworks")
