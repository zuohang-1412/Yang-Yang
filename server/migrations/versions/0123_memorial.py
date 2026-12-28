"""Owner-only memorial intent, never a delivery grant."""

import sqlalchemy as sa
from alembic import op

revision = "0123"
down_revision = "0122"


def upgrade():
    for key in ("beneficiary", "beneficiary_account"):
        op.add_column("oral_history", sa.Column(key, sa.Uuid()))
    op.add_column("oral_history", sa.Column("requirement", sa.String()))


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from oral_history)")):
        raise RuntimeError("不能降级已有口述史或传承意愿的库")
    for key in ("beneficiary", "beneficiary_account", "requirement"):
        op.drop_column("oral_history", key)
