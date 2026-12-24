import sqlalchemy as sa
from alembic import op

revision = "0072"
down_revision = "0071"


def upgrade():
    op.add_column(
        "accounts", sa.Column("migration", sa.JSON(), nullable=False, server_default="{}")
    )
    op.add_column(
        "cloud_samples", sa.Column("held", sa.Boolean(), nullable=False, server_default=sa.false())
    )
    # Recover only an unambiguous last grant. Never infer an acknowledgement.
    op.execute("""
        WITH grants AS (
          SELECT owner AS recipient, receipt, expires, NULL::text AS slot
          FROM capacity_orders
          UNION ALL
          SELECT recipient.account_id, o.receipt, o.expires, s.key
          FROM capacity_orders o
          JOIN people payer ON payer.account_id = o.owner
          JOIN memberships src ON src.person_id = payer.person_id
          JOIN memberships dst ON dst.family_id = src.family_id
          JOIN people recipient ON recipient.person_id = dst.person_id
          CROSS JOIN LATERAL json_each(o.shares) s
          WHERE s.key = concat(o.number, '/', src.member_ref, '/', dst.member_ref)
            AND s.value->>'status' = 'active'
        ), ranked AS (
          SELECT *, rank() OVER (PARTITION BY recipient ORDER BY expires DESC) AS pos,
                 count(*) OVER (PARTITION BY recipient, expires) AS matches
          FROM grants
        )
        UPDATE accounts a SET migration = json_strip_nulls(
          json_build_object('receipt', r.receipt, 'key', r.slot))
        FROM ranked r
        WHERE r.pos = 1 AND r.matches = 1 AND r.recipient = a.account_id
    """)


def downgrade():
    op.drop_column("cloud_samples", "held")
    op.drop_column("accounts", "migration")
