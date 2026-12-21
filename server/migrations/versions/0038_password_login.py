"""Switch to password credentials without assigning passwords to SMS accounts."""

import sqlalchemy as sa
from alembic import op

revision = "0038"
down_revision = "0037"


def upgrade():
    op.add_column("accounts", sa.Column("password_hash", sa.LargeBinary()))
    op.add_column(
        "accounts", sa.Column("failed_attempts", sa.Integer(), nullable=False, server_default="0")
    )
    op.add_column("accounts", sa.Column("locked_until", sa.DateTime(timezone=True)))
    # Keep existing child passwords. The former scrypt salt was the binding UUID.
    op.execute("""
        UPDATE accounts a SET password_hash = bytea 'v0' || uuid_send(b.ref) || b.password
        FROM child_bindings b JOIN people p ON p.person_id=b.kid
        WHERE b.state='bound' AND b.target=a.public_id AND p.account_id=a.account_id
          AND b.password IS NOT NULL
    """)
    op.execute(
        "UPDATE child_bindings SET password=NULL WHERE state='bound' AND password IS NOT NULL"
    )
    # No session or pending authorization based on the former mock proofs survives.
    op.execute("DELETE FROM device_sessions")
    op.execute(
        "UPDATE child_bindings SET state='denied', password=NULL, phone=NULL, key=NULL WHERE state='open'"
    )


def downgrade():
    op.execute("DELETE FROM device_sessions")
    op.drop_column("accounts", "locked_until")
    op.drop_column("accounts", "failed_attempts")
    op.drop_column("accounts", "password_hash")
