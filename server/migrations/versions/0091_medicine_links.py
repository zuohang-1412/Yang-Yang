import sqlalchemy as sa
from alembic import op

revision = "0091"
down_revision = "0090"


def upgrade():
    op.create_table(
        "medicine_links",
        sa.Column("record", sa.Uuid(), primary_key=True),
        sa.Column("revision", sa.Integer(), primary_key=True),
        sa.Column("owner", sa.Uuid(), nullable=False),
        sa.Column("subject", sa.String(), nullable=False),
        sa.Column("request", sa.Uuid(), nullable=False),
        sa.Column("action", sa.String(), nullable=False),
        sa.ForeignKeyConstraint(
            ["owner", "request"], ["medicine_outbounds.owner", "medicine_outbounds.request"]
        ),
    )


def downgrade():
    op.execute("LOCK TABLE medicine_links IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM medicine_links)")):
        raise RuntimeError("仍有用药关联流水")
    op.drop_table("medicine_links")
