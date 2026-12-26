import base64
import hashlib
import json

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects.postgresql import insert

revision = "0097"
down_revision = "0096"


def upgrade():
    from yangyang.family.photos import preview

    for field in ("source_digest", "approval_stamp"):
        op.add_column("photo_grants", sa.Column(field, sa.String(64)))
    table = op.create_table(
        "photo_protection",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("digest", sa.String(64), primary_key=True),
        sa.Column("thumbnail", sa.String(64), nullable=False),
        sa.Column("subjects", sa.JSON(), nullable=False),
        sa.Column("approvals", sa.JSON(), nullable=False),
    )
    conn = op.get_bind()
    adults = set(
        conn.scalars(
            sa.text("""
        select 'member:' || m.family_id || ':' || m.member_ref
        from memberships m join people p using(person_id) join accounts a using(account_id)
        where a.active and not exists(select from child_origins where child_id=m.person_id)
        and not exists(select from parent_links where child_id=m.person_id)
    """)
        )
    )
    for owner, payload in conn.execute(
        sa.text("select owner,payload from private_records where kind='diary' and payload<>''")
    ):
        data = json.loads(payload)
        if not data.get("photo"):
            continue
        tags = set(data.get("journalPeople") or {})
        if data.get("memberKey") is not None:
            tags.add(data["memberKey"])
        tags -= adults
        if not tags:
            continue
        digest = hashlib.sha256(base64.b64decode(data["photo"], validate=True)).hexdigest()
        key = (table.c.owner == owner) & (table.c.digest == digest)
        old = conn.scalar(sa.select(table.c.subjects).where(key)) or []
        subjects = sorted(set(old).union(tags))
        conn.execute(
            insert(table)
            .values(
                thumbnail=hashlib.sha256(preview(base64.b64decode(data["photo"]))).hexdigest(),
                owner=owner,
                digest=digest,
                subjects=subjects,
                approvals={},
            )
            .on_conflict_do_update(index_elements=["owner", "digest"], set_={"subjects": subjects})
        )


def downgrade():
    if op.get_bind().scalar(sa.text("select exists(select from photo_protection)")):
        raise RuntimeError("不能丢失照片保护名单")
    for field in ("source_digest", "approval_stamp"):
        op.drop_column("photo_grants", field)
    op.drop_table("photo_protection")
