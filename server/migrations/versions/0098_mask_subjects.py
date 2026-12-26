"""Keep original photo labels for redaction without changing preview grants."""

import base64
import hashlib
import json

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import insert

revision = "0098"
down_revision = "0097"


def upgrade():
    table = op.create_table(
        "mask_subjects",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("digest", sa.String(64), primary_key=True),
        sa.Column("subject", sa.String(100), primary_key=True),
    )
    conn = op.get_bind()
    for owner, payload in conn.execute(
        sa.text("select owner,payload from private_records where kind='diary' and payload<>''")
    ).yield_per(16):
        data = json.loads(payload)
        tags = set(data.get("journalPeople") or {})
        if data.get("memberKey") is not None:
            tags.add(data["memberKey"])
        if not tags or not data.get("photo"):
            continue
        digest = hashlib.sha256(base64.b64decode(data["photo"], validate=True)).hexdigest()
        conn.execute(
            insert(table).on_conflict_do_nothing(),
            [{"owner": owner, "digest": digest, "subject": tag} for tag in tags],
        )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from mask_subjects)")):
        raise RuntimeError("不能丢失遮挡保护名单")
    op.drop_table("mask_subjects")
