"""Voluntary check-ins and content-free receipts."""

import sqlalchemy as sa
from alembic import op

revision = "0134"
down_revision = "0133"


def upgrade():
    op.create_table(
        "check_in",
        sa.Column("relation", sa.Uuid(), primary_key=True),
        sa.Column("ticket", sa.Uuid(), primary_key=True),
        sa.Column("author", sa.Uuid(), nullable=False),
        sa.Column("recipient", sa.Uuid(), nullable=False),
        sa.Column("sent", sa.Integer(), nullable=False),
        sa.Column("payload", sa.LargeBinary(), nullable=False),
        sa.Column("location", sa.LargeBinary()),
        sa.Column("stopped", sa.Boolean(), nullable=False),
    )
    op.create_table(
        "check_in_audit",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("relation", sa.Uuid(), nullable=False),
        sa.Column("ticket", sa.Uuid(), nullable=False),
        sa.Column("actor", sa.Uuid(), nullable=False),
        sa.Column("event", sa.String(), nullable=False),
        sa.Column("at", sa.Integer(), nullable=False),
    )


def downgrade():
    for table in ("check_in", "check_in_audit"):
        if op.get_bind().scalar(sa.text(f"select exists(select from {table})")):
            raise RuntimeError("保留报平安和审计记录")
    op.drop_table("check_in_audit")
    op.drop_table("check_in")
