"""Invalidate annual selections across interruptions, even between two reads."""

import sqlalchemy as sa
from alembic import op

revision = "0114"
down_revision = "0113"
sources = ("guardian_verifications", "child_managers")


def upgrade():
    op.create_table(
        "annual_selections",
        sa.Column("kind", sa.String(), primary_key=True),
        sa.Column("key", sa.Uuid(), primary_key=True),
        sa.Column("child", sa.Uuid(), nullable=False),
        sa.Column("parent", sa.Uuid(), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("state", sa.String(), nullable=False),
    )
    op.execute("""
        CREATE FUNCTION reset_growth_selection() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
            IF TG_OP = 'DELETE' OR OLD IS DISTINCT FROM NEW THEN
                UPDATE annual_selections SET state='available', revision=revision+1
                 WHERE child=OLD.child_id AND parent=OLD.account_id;
            END IF;
            RETURN OLD;
        END $$""")
    for table in sources:
        op.execute(f"""CREATE TRIGGER reset_growth AFTER UPDATE OR DELETE ON {table}
            FOR EACH ROW EXECUTE FUNCTION reset_growth_selection()""")


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from chore_agreements)")):
        raise RuntimeError("不能降级有家务、成长回忆或零花钱的库")
    if op.get_bind().scalar(
        sa.text("select exists(select from annual_selections) or exists(select from study_clocks)")
    ):
        raise RuntimeError("不能降级有专注或年度回忆的库")
    for table in sources:
        op.execute(f"DROP TRIGGER reset_growth ON {table}")
    op.execute("DROP FUNCTION reset_growth_selection()")
    op.drop_table("annual_selections")
