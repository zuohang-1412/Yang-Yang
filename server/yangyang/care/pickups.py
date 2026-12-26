import hashlib
from datetime import UTC, datetime, timedelta
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Response
from pydantic import AwareDatetime, Field
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError

from yangyang.children.models import ChildManager
from yangyang.family.elder_models import ElderInvitation, ElderLink
from yangyang.family.models import Family
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

from .api import managed_rows
from .models import Pickup
from .scope import eligible, lock_scope

router = APIRouter(
    prefix="/v1", responses={s: {"model": Problem} for s in (401, 403, 404, 409, 422)}
)
URL = "/pickups"


class PickupRequest(Model):
    request_id: UUID
    action: str = ""
    revision: int = 0
    family_id: str = ""
    child_ref: str = ""
    recipient_ref: str = ""
    place: str = Field(default="", max_length=100)
    at: str = ""


class PickupView(Model):
    request_id: UUID
    revision: int
    family_id: UUID
    child_ref: UUID
    child: str
    at: AwareDatetime
    place: str
    proposed: str
    confirmed_at: str
    confirmed_by: str
    status: str
    side: Literal["owner", "active", "pending"]
    active_ref: str
    pending_ref: str
    closed: bool
    active: str
    pending: str


class PickupList(Model):
    items: list[PickupView]


def scope(p):
    return eligible(p.owner).where(Family.family_id == p.family, ElderLink.child_id == p.child)


def parent_source(db, current, p):
    rows = managed_rows(current).subquery()
    return db.execute(
        select(rows)
        .join(ChildManager, ChildManager.authorization_ref == rows.c.authorization_ref)
        .where(
            rows.c.person_id == p.child,
            rows.c.family_id == p.family,
            ChildManager.role == "primary",
        )
    ).first()


@router.get(URL, operation_id="pickups")
def pickups(current: Current, db: DB, response: Response) -> PickupList:
    response.headers["Cache-Control"] = "no-store"
    actor = current[1].account_id
    links = (
        select(ElderLink.invitation_id)
        .join_from(
            ElderLink, ElderInvitation, ElderLink.invitation_id == ElderInvitation.invitation_id
        )
        .where(ElderInvitation.recipient_id == actor)
    )
    result = []
    for p in db.scalars(
        select(Pickup)
        .where((Pickup.owner == actor) | Pickup.active.in_(links) | Pickup.pending.in_(links))
        .order_by(Pickup.at)
    ):
        sources = {r.invitation_id: r for r in db.execute(scope(p))}
        now = datetime.now(UTC)
        closed = now >= p.at
        expired = now >= p.at + timedelta(hours=2)
        source = next(iter(sources.values()), None)
        a, b = sources.get(p.active), sources.get(p.pending)
        if p.owner == actor:
            source = parent_source(db, current, p)
            if not source:
                continue
            side = "owner"
        elif expired:
            continue
        elif a and a.recipient_id == actor:
            side = "active"
        elif not closed and b and b.recipient_id == actor:
            side = "pending"
        else:
            continue
        if closed:
            b = None
        if expired:
            a = None
        result.append(
            PickupView(
                request_id=p.id,
                revision=p.revision,
                family_id=p.family,
                child_ref=source.child_ref,
                child=f"{source.family_name} · {source.child_name}（{source.child_number}）"
                if side == "owner"
                else source.child_name,
                at=p.at,
                proposed=p.proposed.isoformat()
                if p.proposed and a and not closed and now < p.proposed and side != "pending"
                else "",
                place="" if side == "pending" else p.place,
                side=side,
                closed=closed or bool(p.confirmed_at),
                confirmed_at=p.confirmed_at.isoformat() if p.confirmed_at else "",
                confirmed_by=p.confirmed_by if p.confirmed_at and side == "owner" else "",
                active_ref=str(a.recipient_ref) if a and side == "owner" else "",
                pending_ref=str(b.recipient_ref) if b and side == "owner" else "",
                active=f"{a.recipient_name}（{a.yangyang_id}）" if a and side == "owner" else "",
                pending=f"{b.recipient_name}（{b.yangyang_id}）" if b and side == "owner" else "",
                status="已接到"
                if p.confirmed_at
                else "待核对"
                if closed
                else "等待接受"
                if side == "pending"
                else "已接受，未确认接到"
                if a
                else "等待接受"
                if b and not p.active
                else "待重新安排",
            )
        )
    return PickupList(items=result)


@router.post(URL, operation_id="changePickup")
def change_pickup(body: PickupRequest, current: Current, db: DB, response: Response) -> PickupList:
    actor = current[1].account_id
    conflict = HTTPException(409, "pickup_changed")
    p = db.get(Pickup, body.request_id, with_for_update=True)
    if not body.action:
        try:
            at = datetime.fromisoformat(body.at)
        except ValueError:
            raise conflict from None
        if not at.tzinfo or not body.place.strip():
            raise conflict
        if p:
            if (
                p.owner != actor
                or p.original != hashlib.sha256(body.model_dump_json().encode()).hexdigest()
            ):
                raise conflict
            return pickups(current, db, response)
        if at <= datetime.now(UTC):
            raise conflict
        p = Pickup(
            original=hashlib.sha256(body.model_dump_json().encode()).hexdigest(),
            id=body.request_id,
            owner=actor,
            place=body.place.strip(),
            at=at,
            revision=0,
        )
    elif body.action == "confirm":
        if not p or not p.active or actor == p.owner:
            raise conflict
        replay = p.confirmed_at is not None
        if p.revision != body.revision + int(replay) or (replay and p.confirmer != actor):
            raise conflict
        locked = lock_scope(db, p.owner, actor, p.family)
        target = locked.where(ElderLink.invitation_id == p.active, ElderLink.child_id == p.child)
        if not db.execute(target).one_or_none():
            raise conflict
        # 行锁等待期间代管时段可能结束，取得所有锁后重新计算资格。
        source = db.execute(target).one_or_none()
        now = datetime.now(UTC)
        if (
            not source
            or now >= current[0].expires_at
            or now >= p.at + timedelta(hours=2)
            or body.family_id not in ("", str(p.family))
            or body.child_ref not in ("", str(source.child_ref))
            or body.recipient_ref not in ("", str(source.recipient_ref))
        ):
            raise conflict
        if not replay:
            p.proposed = None
            p.confirmed_at = now
            p.confirmer = actor
            p.confirmed_by = f"{source.recipient_name}（{source.yangyang_id}）"
            p.pending = None
            p.revision += 1
            db.commit()
        return pickups(current, db, response)
    elif not p or p.confirmed_at or p.revision != body.revision:
        raise conflict
    if body.action and actor == p.owner and not parent_source(db, current, p):
        raise conflict
    if body.action and body.action != "revoke" and datetime.now(UTC) >= p.at:
        raise conflict
    if body.action == "withdraw" and actor == p.owner and p.proposed:
        p.proposed = None
    elif body.action in ("propose", "agree", "decline"):
        if not p.active or p.pending or (actor == p.owner) != (body.action == "propose"):
            raise conflict
        source = db.execute(scope(p).where(ElderLink.invitation_id == p.active)).first()
        if not source or actor not in (p.owner, source.recipient_id):
            raise conflict
        locked = lock_scope(db, p.owner, source.recipient_id, p.family).where(
            ElderLink.invitation_id == p.active, ElderLink.child_id == p.child
        )
        # 等待行锁后按当前时刻再验证一次时限。
        if not db.execute(locked).first():
            raise conflict
        if not db.execute(locked).first():
            raise conflict
        now = datetime.now(UTC)
        if now >= current[0].expires_at or now >= p.at:
            raise conflict
        if body.action == "propose":
            try:
                proposed = datetime.fromisoformat(body.at)
            except ValueError:
                raise conflict from None
            if not proposed.tzinfo or proposed <= now or proposed == p.at:
                raise conflict
            p.proposed = proposed
        else:
            if not p.proposed or p.proposed <= now:
                raise conflict
            if body.action == "agree":
                p.at = p.proposed
            p.proposed = None
    elif body.action in ("", "invite"):
        if actor != p.owner:
            raise conflict
        options = eligible(actor) if not body.action else scope(p)
        target = next(
            (
                r
                for r in db.execute(options)
                if str(r.recipient_ref) == body.recipient_ref
                and (
                    body.action
                    or (str(r.family_id) == body.family_id and str(r.child_ref) == body.child_ref)
                )
            ),
            None,
        )
        if not target or target.invitation_id == p.active:
            raise conflict
        locked = lock_scope(db, actor, target.recipient_id, target.family_id)
        if not db.execute(locked.where(ElderLink.invitation_id == target.invitation_id)).first():
            raise conflict
        if (
            p.proposed
            and p.proposed > datetime.now(UTC)
            and db.execute(scope(p).where(ElderLink.invitation_id == p.active)).first()
        ):
            raise conflict
        p.proposed = None
        p.family, p.child, p.pending = target.family_id, target.child_id, target.invitation_id
        db.add(p)
    elif body.action == "revoke" and actor == p.owner:
        p.proposed = None
        p.active = p.pending = None
    elif body.action in ("accept", "reject") and p.pending and actor != p.owner:
        locked = lock_scope(db, p.owner, actor, p.family)
        if not db.execute(
            locked.where(ElderLink.invitation_id == p.pending, ElderLink.child_id == p.child)
        ).first():
            raise conflict
        if body.action == "accept":
            p.active = p.pending
        p.pending = None
    else:
        raise conflict
    if body.action != "revoke" and datetime.now(UTC) >= p.at:
        raise conflict
    p.revision += 1
    try:
        db.commit()
    except IntegrityError:
        raise conflict from None
    return pickups(current, db, response)
