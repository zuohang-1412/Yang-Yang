import sqlalchemy as sa
from alembic import op

revision = "0089"
down_revision = "0088"


def upgrade():
    op.create_table(
        "medicine_outbounds",
        sa.Column("owner", sa.Uuid(), primary_key=True),
        sa.Column("request", sa.Uuid(), primary_key=True),
        sa.Column("batch", sa.Uuid(), nullable=False),
        sa.Column("amount", sa.BigInteger(), nullable=False),
        sa.Column("before", sa.BigInteger(), nullable=False),
        sa.ForeignKeyConstraint(
            ["owner", "batch"], ["medicine_intakes.owner", "medicine_intakes.request"]
        ),
        sa.CheckConstraint("amount > 0 AND amount <= before"),
    )


def downgrade():
    op.execute("LOCK TABLE medicine_outbounds IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM medicine_outbounds)")):
        raise RuntimeError("已有出库流水")
    op.drop_table("medicine_outbounds")
