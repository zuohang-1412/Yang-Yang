import sqlalchemy as sa
from alembic import op

revision = "0070"
down_revision = "0069"


# Preserve the first loss of eligibility even between two reads, including
# bulk deletes. Never alter an order's owner, receipt or pool allocation.
EVENTS = {
    "memberships": (
        "DELETE OR UPDATE OF member_ref, person_id, family_id",
        "OLD.member_ref::text IN (b->>'source', b->>'target')",
    ),
    "accounts": (
        "UPDATE OF active",
        "NOT NEW.active AND OLD.public_id IN (b->>'buyer', b->>'next')",
    ),
    "people": (
        "UPDATE OF account_id",
        "OLD.account_id IS DISTINCT FROM NEW.account_id AND OLD.person_id::text IN (b->>'left', b->>'right')",
    ),
    "partnerships": (
        "INSERT OR UPDATE",
        "(NEW.ended_at IS NOT NULL OR NEW.first_stopped IS NOT NULL OR NEW.second_stopped IS NOT NULL) AND NEW.first_id::text IN (b->>'left', b->>'right') AND NEW.second_id::text IN (b->>'left', b->>'right')",
    ),
    "parent_links": ("INSERT", "NEW.child_id::text IN (b->>'left', b->>'right')"),
    "child_origins": ("INSERT", "NEW.child_id::text IN (b->>'left', b->>'right')"),
}


def upgrade():
    op.add_column(
        "capacity_orders", sa.Column("billing", sa.JSON(), nullable=False, server_default="{}")
    )

    for table, (event, condition) in EVENTS.items():
        op.execute(f"""
        CREATE FUNCTION bill_loss_{table}() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          UPDATE capacity_orders SET billing =
            (billing::jsonb || jsonb_build_object('lost', clock_timestamp()))::json
          WHERE billing->>'key' IS NOT NULL AND billing->>'lost' IS NULL
            AND (SELECT {condition} FROM (SELECT billing AS b) AS record);
          RETURN NULL;
        END $$""")
        op.execute(f"""CREATE TRIGGER bill_loss AFTER {event} ON {table}
            FOR EACH ROW EXECUTE FUNCTION bill_loss_{table}()""")


def downgrade():
    for table in EVENTS:
        op.execute(f"DROP TRIGGER bill_loss ON {table}")
        op.execute(f"DROP FUNCTION bill_loss_{table}()")
    op.drop_column("capacity_orders", "billing")
