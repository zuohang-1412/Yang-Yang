"""Keep fictional review records separate from owner instructions."""

import sqlalchemy as sa
from alembic import op

revision = "0126"
down_revision = "0125"


def upgrade():
    op.create_table(
        "legacy_review",
        sa.Column("ref", sa.Uuid(), primary_key=True),
        *(
            sa.Column(k, sa.Uuid(), nullable=False)
            for k in ("family", "subject", "owner", "applicant", "account")
        ),
        sa.Column("category", sa.String(), nullable=False),
        sa.Column("history", sa.JSON(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from legacy_review)")):
        raise RuntimeError("不能降级已有核验记录的库")
    op.drop_table("legacy_review")
