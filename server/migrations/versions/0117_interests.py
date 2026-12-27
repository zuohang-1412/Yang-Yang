"""Expire interest copies even across a temporary loss of eligibility."""

import sqlalchemy as sa
from alembic import op

revision = "0117"
down_revision = "0116"

conditions = {
    "child_managers": "child=OLD.child_id AND recipient=OLD.account_id",
    "guardian_verifications": "child=OLD.child_id AND recipient=OLD.account_id",
    "memberships": "target->>'childMember'=OLD.member_ref::text OR target->>'parentMember'=OLD.member_ref::text",
    "families": "target->>'family'=OLD.family_id::text",
    "accounts": "(owner=OLD.account_id OR recipient=OLD.account_id) AND (TG_OP='DELETE' OR NOT NEW.active)",
}


def upgrade():
    op.create_table(
        "interests",
        sa.Column("ticket", sa.Uuid(), primary_key=True),
        *(sa.Column(name, sa.Uuid(), nullable=False) for name in ("owner", "child", "recipient")),
        sa.Column("text", sa.String(500), nullable=False),
        sa.Column("target", sa.JSON(), nullable=False),
        sa.Column("active", sa.Boolean(), nullable=False),
    )
    for table, condition in conditions.items():
        op.execute(f"""
        CREATE FUNCTION expire_interest_{table}() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
            IF TG_OP='DELETE' OR to_jsonb(OLD) IS DISTINCT FROM to_jsonb(NEW) THEN
                UPDATE interests SET active=false, text='' WHERE active AND ({condition});
            END IF;
            RETURN OLD;
        END $$""")
        fields = {
            "memberships": "member_ref, family_id, person_id",
            "accounts": "active, account_id",
            "families": "family_id, roster_version",
            "guardian_verifications": "child_id, account_id, state, version, verified_at, valid_until",
            "child_managers": "child_id, account_id, authorization_ref, suspended_at, starts_at, ends_at",
        }
        event = "UPDATE OF " + fields[table] if table in fields else "UPDATE"
        op.execute(f"""CREATE TRIGGER expire_interest AFTER {event} OR DELETE ON {table}
            FOR EACH ROW EXECUTE FUNCTION expire_interest_{table}()""")


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from interests)")):
        raise RuntimeError("不能降级已有兴趣分享或撤回记录的库")
    for table in conditions:
        op.execute(f"DROP TRIGGER expire_interest ON {table}")
        op.execute(f"DROP FUNCTION expire_interest_{table}()")
    op.drop_table("interests")
