import sqlalchemy as sa
from alembic import op

revision = "0145"
down_revision = "0144"


def upgrade():
    op.create_table(
        "community_profiles",
        sa.Column("owner", sa.Uuid(), sa.ForeignKey("accounts.account_id"), primary_key=True),
        sa.Column("public_id", sa.String(), nullable=False, unique=True),
        sa.Column("alias", sa.String(), nullable=False),
        sa.Column("portrait", sa.String(), nullable=False),
        sa.Column("intro", sa.String(), nullable=False),
    )


def downgrade():
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT 1 FROM community_profiles)")):
        raise RuntimeError("存在社区身份，不可降级")
    op.drop_table("community_profiles")
