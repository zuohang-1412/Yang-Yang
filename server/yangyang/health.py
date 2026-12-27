from datetime import datetime, timedelta
from uuid import UUID, uuid5

from fastapi import APIRouter, HTTPException, Request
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


class HealthSelection(Model):
    owner: str = Field(max_length=16)
    target: str = Field(max_length=64)


class HealthMoment(Model):
    category: str
    value: str
    author: str
    recorded: str
    occurred: str
    appointment: bool


class HealthHistory(Model):
    items: list[HealthMoment]
    until: str
    local_target: str


def growth_moments(db, member, actor, key, names):
    from .children.growth import history, latest_clinic, timeline_recorder, tooth_chart

    for e in history(db, member, actor, key, names, timeline=True):
        if (
            e.activity not in {"height", "weight", "measurement", "milestone", "vaccine"}
            or not e.fact
        ):
            continue
        parts = e.fact.split(" · ")
        when = ""
        if e.activity == "vaccine" and len(parts) >= 3:
            when = parts[1]
        elif e.activity in {"measurement", "milestone"}:
            when = parts[0]
        yield HealthMoment(
            category="疫苗" if e.activity == "vaccine" else "成长",
            value=e.fact,
            author=e.recorder,
            recorded=e.created_at,
            occurred=when,
            appointment=False,
        )
    clinic = latest_clinic(db, member.member_ref)
    if clinic and clinic.day:
        yield HealthMoment(
            category="儿保",
            value=f"儿保预约 · 第 {clinic.revision} 版",
            author=timeline_recorder(key, member, clinic.author, names),
            recorded="",
            occurred=clinic.day.isoformat(),
            appointment=True,
        )
    chart, revision, paths = tooth_chart(db, member.member_ref)
    labels = {"milk": "乳牙", "loss": "乳牙脱落", "permanent": "恒牙萌出"}
    for position, milk in chart.items():
        for tooth in paths[position]:
            if tooth.event == "milk" and tooth is not milk:
                continue
            yield HealthMoment(
                category="成长",
                value=f"{labels[tooth.event]} {tooth.position} · 牙图第 {revision} 版",
                author=timeline_recorder(key, member, tooth.author, names),
                recorded="",
                occurred=tooth.day.isoformat(),
                appointment=False,
            )


@router.post("/v1/health/timeline", operation_id="healthTimeline")
def timeline(body: HealthSelection, request: Request, current: Current, db: DB) -> HealthHistory:
    from .care.api import managed_children
    from .children.growth import scopes
    from .family.models import Membership

    actor = current[1].account_id
    key = request.app.state.key
    denied = HTTPException(403, "health_denied")
    result = HealthHistory(items=[], until="", local_target="")
    if body.target:
        if body.owner != current[1].public_id:
            raise denied
        for member, _, _, ticket, _, names in scopes(db, actor, key, with_names=True):
            if ticket != body.target:
                continue
            result.items.extend(growth_moments(db, member, actor, key, names))
            for c in managed_children(request, current, db).items:
                if c.child_ref == member.member_ref:
                    result.local_target = f"{c.family_id}/{c.child_ref}/{c.authorization_ref}"
            return result
        raise denied

    owner = db.scalar(
        select(Account.account_id)
        .where(Account.public_id == body.owner, Account.active)
        .with_for_update()
    )
    if not owner:
        raise denied
    notes = select(HealthNote).where(HealthNote.owner == owner)
    if actor == owner:
        result.local_target = "self"
        for member in db.scalars(
            select(Membership)
            .where(Membership.person_id == current[2].person_id)
            .order_by(Membership.member_ref)
        ):
            result.items.extend(growth_moments(db, member, actor, key, None))
    else:
        grants = db.scalars(
            select(HealthGrant).where(
                HealthGrant.owner == owner,
                HealthGrant.recipient == actor,
                HealthGrant.right == "查看",
                HealthGrant.until_at > func.clock_timestamp(),
            )
        ).all()
        if not grants:
            raise denied
        result.until = min(g.until_at for g in grants).isoformat()
        notes = notes.where(HealthNote.category.in_([g.category for g in grants]))
    for n in db.scalars(notes.order_by(HealthNote.recorded.desc(), HealthNote.id)):
        result.items.append(
            HealthMoment(
                category=n.category,
                value=f"{n.value} {n.unit}".strip(),
                author=n.author,
                recorded=n.recorded.isoformat(),
                occurred="",
                appointment=False,
            )
        )
    return result
