"""Record a preference for one exact authorization, never change authority."""

import sqlalchemy as sa
from alembic import op

revision = "0116"
down_revision = "0115"


def upgrade():
    op.create_table(
        "assistance_choices",
        sa.Column("token", sa.String(64), primary_key=True),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("adjust", sa.Boolean(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from assistance_choices)")):
        raise RuntimeError("已有协助核对记录，禁止回退")
    op.drop_table("assistance_choices")
