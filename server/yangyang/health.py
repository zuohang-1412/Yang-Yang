from datetime import datetime, timedelta
from uuid import UUID, uuid5

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import DateTime, func, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Mapped, mapped_column

from .database import Base
from .identity.api import DB, Current
from .identity.models import Account
from .identity.schema import Model, Problem

router = APIRouter(responses={s: {"model": Problem} for s in (401, 403, 409, 422)})
RIGHTS = {"查看", "代记", "导出", "分享"}


class HealthGrant(Base):
    __tablename__ = "health_grants"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    recipient: Mapped[UUID] = mapped_column(primary_key=True)
    category: Mapped[str] = mapped_column(primary_key=True)
    right: Mapped[str] = mapped_column(primary_key=True)
    until_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class HealthNote(Base):
    __tablename__ = "health_notes"
    id: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID]
    category: Mapped[str]
    author: Mapped[str]
    value: Mapped[str]
    unit: Mapped[str]
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class HealthRequest(Model):
    owner: str = Field(max_length=16)
    category: str
    action: str
    request_id: str = Field(default="", max_length=36)
    recipient: str = Field(default="", max_length=16)
    right: str = ""
    minutes: int = Field(default=0, ge=0, le=525600)
    value: str = Field(default="", max_length=500)
    unit: str = Field(default="", max_length=30)


class HealthEntry(Model):
    id: str
    author: str
    value: str
    unit: str
    recorded: str
    source: str


class HealthPermission(Model):
    recipient: str
    right: str
    until: str


class HealthResult(Model):
    items: list[HealthEntry]
    grants: list[HealthPermission]
    until: str


@router.post("/v1/health", operation_id="healthProfile")
def health(body: HealthRequest, current: Current, db: DB) -> HealthResult:
    actor = current[1]
    cat = body.category
    action = body.action
    denied = HTTPException(403, "health_denied")
    if cat not in {
        "血压",
        "血糖",
        "心率",
        "过敏",
        "视力",
        "体检",
        "慢病",
    } or action not in RIGHTS | {"授权", "权限"}:
        raise denied
    if any(not s.isprintable() for s in (body.owner, body.recipient, body.value, body.unit)):
        raise HTTPException(422, "invalid_input")
    # Serialize reads, writes and revocations for this owner before checking the clock.
    owner = db.scalar(
        select(Account.account_id)
        .where(Account.public_id == body.owner, Account.active)
        .with_for_update()
    )
    if not owner:
        raise denied
    now = db.scalar(select(func.clock_timestamp()))
    result = HealthResult(items=[], grants=[], until="")
    if owner != actor.account_id:
        if action not in RIGHTS:
            raise denied
        grant = db.get(HealthGrant, (owner, actor.account_id, cat, action))
        if not grant or grant.until_at <= now:
            raise denied
        result.until = grant.until_at.isoformat()
    if action == "授权":
        recipient = db.scalar(
            select(Account.account_id).where(Account.public_id == body.recipient, Account.active)
        )
        if not recipient or recipient == owner or body.right not in RIGHTS:
            raise denied
        key = (owner, recipient, cat, body.right)
        old = db.get(HealthGrant, key)
        if body.minutes:
            db.merge(
                HealthGrant(
                    owner=owner,
                    recipient=recipient,
                    category=cat,
                    right=body.right,
                    until_at=now + timedelta(minutes=body.minutes),
                )
            )
        elif old:
            db.delete(old)
        db.flush()
    if action in {"授权", "权限"}:
        rows = db.execute(
            select(HealthGrant, Account.public_id)
            .join(Account, Account.account_id == HealthGrant.recipient)
            .where(
                HealthGrant.owner == owner, HealthGrant.category == cat, HealthGrant.until_at > now
            )
        )
        result.grants = [
            HealthPermission(recipient=uid, right=g.right, until=g.until_at.isoformat())
            for g, uid in rows
        ]
    elif action == "代记":
        if not body.value.strip() or (
            cat in {"血压", "血糖", "心率", "视力"} and not body.unit.strip()
        ):
            raise HTTPException(422, "invalid_input")
        try:
            request_id = UUID(body.request_id)
        except ValueError:
            raise HTTPException(422, "invalid_input") from None
        if request_id.version != 4:
            raise HTTPException(422, "invalid_input")
        # An author cannot reserve another author's retry key.
        key = uuid5(actor.account_id, str(request_id))
        db.execute(
            insert(HealthNote)
            .values(
                id=key,
                owner=owner,
                category=cat,
                author=actor.public_id,
                value=body.value,
                unit=body.unit,
                recorded=now,
            )
            .on_conflict_do_nothing()
        )
        note = db.get(HealthNote, key)
        if (note.owner, note.category, note.author, note.value, note.unit) != (
            owner,
            cat,
            actor.public_id,
            body.value,
            body.unit,
        ):
            raise HTTPException(409, "health_conflict")
    else:
        notes = db.scalars(
            select(HealthNote)
            .where(HealthNote.owner == owner, HealthNote.category == cat)
            .order_by(HealthNote.recorded.desc())
        )
        result.items = [
            HealthEntry(
                id=str(n.id) if action == "查看" else "",
                author=n.author if action == "查看" else "",
                value=n.value,
                unit=n.unit,
                recorded=n.recorded.isoformat(),
                source="手记",
            )
            for n in notes
        ]
    db.commit()
    return result
