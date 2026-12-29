"""Family care is scoped to a live relationship, never a family-wide grant."""

from datetime import UTC, datetime, timedelta
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import func, select, update

from yangyang.children.models import ChildManager, ChildOrigin, ParentLink
from yangyang.family.elder_models import ElderInvitation, ElderLink, invitation_tail
from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, DeviceSession, Person
from yangyang.identity.schema import Model, Problem

from .models import BowelRecord, CareGrant, Feeding, SleepStart

router = APIRouter(
    prefix="/v1/basic-care", responses={n: {"model": Problem} for n in (401, 403, 404, 409, 422)}
)
TYPES = {"food": Feeding, "bowel": BowelRecord, "sleep": SleepStart}


class BasicCareScope(Model):
    family_id: UUID
    ref: UUID
    elder: bool


class BasicCareSwitch(BasicCareScope):
    relation_id: UUID
    enabled: bool
    revision: int = Field(ge=0)


class BasicCareChange(BasicCareScope):
    action: Literal["add", "edit", "delete"]
    category: Literal["sleep", "food", "bowel"]
    note: str = Field(max_length=200, pattern=r"^[^\x00]*$")
    quantity: int = Field(ge=0, le=10000, strict=True)
    unit: Literal["", "毫升", "克", "分钟"]
    request_id: UUID
    record_id: str = Field(max_length=36)
    version: str = Field(max_length=48)
    occurred: str = Field(default="", max_length=48)
    revision: int = Field(ge=0)


class BasicCareLink(Model):
    relation_id: UUID
    name: str
    role: str
    tail: str
    enabled: bool
    revision: int


class BasicCareItem(Model):
    id: UUID
    version: str
    category: str
    note: str
    quantity: float
    unit: str
    author: str
    mine: bool
    occurred: str


class BasicCareBoard(Model):
    enabled: bool
    child: str
    revision: int
    links: list[BasicCareLink]
    items: list[BasicCareItem]


def missing():
    return HTTPException(404, "care_unavailable")


def links(family, child=None):
    q = (
        select(ElderLink, ElderInvitation.role, Person.nickname)
        .join(ElderInvitation, ElderInvitation.invitation_id == ElderLink.invitation_id)
        .join(Person, Person.person_id == ElderLink.elder_id)
        .join(Account, Account.account_id == Person.account_id)
        .where(
            ElderLink.family_id == family,
            ElderInvitation.recipient_id == Person.account_id,
            ElderInvitation.family_id == family,
            ElderInvitation.child_id == ElderLink.child_id,
            ElderInvitation.status == "accepted",
            Account.active,
        )
        .order_by(ElderLink.confirmed_at, ElderLink.invitation_id)
    )
    return q if child is None else q.where(ElderLink.child_id == child)


def resolve(db, current, scope):
    # Serialize changes to membership, permissions and records for this home.
    family = scope.family_id
    if not db.get(Family, family, with_for_update=True):
        raise missing()
    session, _, person = current
    if not db.scalar(
        select(DeviceSession.scope_id).where(
            DeviceSession.scope_id == session.scope_id,
            DeviceSession.expires_at > func.clock_timestamp(),
        )
    ):
        raise HTTPException(401, "sign_in_required")
    tie = None
    if scope.elder:
        tie = db.scalar(
            links(family).where(
                ElderLink.elder_id == person.person_id, ElderLink.invitation_id == scope.ref
            )
        )
        if not tie:
            raise missing()
        child = tie.child_id
    else:
        child = db.scalar(
            select(ParentLink.child_id)
            .join(
                Membership,
                (Membership.family_id == ParentLink.family_id)
                & (Membership.person_id == ParentLink.child_id),
            )
            .where(
                ParentLink.family_id == family,
                ParentLink.parent_id == person.person_id,
                Membership.member_ref == scope.ref,
            )
        )
    if not child:
        raise missing()
    kid = db.get(Person, child, with_for_update=True)
    origin = db.get(ChildOrigin, child)
    now = db.scalar(select(func.clock_timestamp()))
    if (
        not origin
        or kid.account_id is not None
        or (origin.birth_date and origin.birth_date > now.date())
    ):
        raise missing()
    manager = db.scalar(
        select(ChildManager)
        .join(Account, Account.account_id == ChildManager.account_id)
        .join(Person, Person.account_id == Account.account_id)
        .join(ParentLink, ParentLink.parent_id == Person.person_id)
        .where(
            ChildManager.child_id == child,
            ParentLink.child_id == child,
            ParentLink.family_id == family,
            ChildManager.role == "primary",
            ChildManager.suspended_at.is_(None),
            ChildManager.starts_at <= now,
            ChildManager.ends_at.is_(None) | (ChildManager.ends_at > now),
            Account.active,
        )
    )
    if not manager:
        raise missing()
    return kid, tie, now


def item(row, kind, actor):
    sleep = kind == "sleep"
    food = kind == "food"
    amount = 0.0
    unit = ""
    if sleep:
        amount = (row.ended - row.occurred).total_seconds() // 60 if row.ended else 0
        unit = "分钟"
    elif food:
        amount, unit = row.amount, row.unit
    return BasicCareItem(
        id=row.id,
        version=row.recorded.isoformat(),
        category=kind,
        note="" if sleep else row.note,
        quantity=amount,
        unit=unit,
        author=row.author,
        mine=row.author_id == actor and row.target.startswith("basic:"),
        occurred=row.occurred.isoformat(),
    )


def board(db, scope, kid, tie, actor):
    result = BasicCareBoard(
        enabled=tie is None or tie.basic_enabled,
        child=kid.nickname,
        revision=tie.basic_revision if tie else 0,
        links=[],
        items=[],
    )
    if not result.enabled:
        return result
    if not tie:
        for link, role, name in db.execute(links(scope.family_id, kid.person_id)):
            result.links.append(
                BasicCareLink(
                    relation_id=link.invitation_id,
                    name=name,
                    role=role,
                    tail=invitation_tail(link.invitation_id),
                    enabled=link.basic_enabled,
                    revision=link.basic_revision,
                )
            )
    for kind, table in TYPES.items():
        query = select(table).filter_by(family_id=scope.family_id, child_id=kid.person_id)
        if kind == "food":
            query = query.where(Feeding.merged_into == "")
        rows = db.scalars(query.order_by(table.occurred.desc(), table.id))
        result.items.extend(item(r, kind, actor) for r in rows)
    result.items.sort(key=lambda x: x.occurred, reverse=True)
    return result


@router.post("", operation_id="basicCare")
def read_basic(scope: BasicCareScope, current: Current, db: DB) -> BasicCareBoard:
    kid, tie, _ = resolve(db, current, scope)
    return board(db, scope, kid, tie, current[1].account_id)


@router.post("/switch", operation_id="switchBasicCare")
def switch_basic(body: BasicCareSwitch, current: Current, db: DB) -> BasicCareBoard:
    if body.elder:
        raise missing()
    kid, _, now = resolve(db, current, body)
    link = db.scalar(
        links(body.family_id, kid.person_id).where(ElderLink.invitation_id == body.relation_id)
    )
    if not link:
        raise missing()
    if link.basic_revision != body.revision:
        raise HTTPException(409, "care_changed")
    if link.basic_enabled != body.enabled:
        link.basic_enabled = body.enabled
        link.basic_revision += 1
        if not body.enabled:
            db.execute(
                update(CareGrant)
                .where(
                    CareGrant.link_invitation_id == body.relation_id,
                    CareGrant.status.in_(("pending", "accepted")),
                )
                .values(status="revoked", revoked_at=now)
            )
        db.flush()
    result = board(db, body, kid, None, current[1].account_id)
    db.commit()
    return result


def fields(body):
    note = body.note.strip()
    if body.category == "bowel" and not body.unit and not body.quantity and note:
        return {"note": note}
    if body.category == "sleep" and body.unit == "分钟" and 0 < body.quantity <= 1440 and not note:
        return {}
    if (
        body.category == "food"
        and body.unit in ("毫升", "克", "分钟")
        and body.quantity
        and (body.unit != "分钟" or body.quantity <= 1440)
    ):
        return {"amount": float(body.quantity), "unit": body.unit, "note": note}
    raise HTTPException(422, "invalid_input")


def occurrence(body: BasicCareChange, now: datetime) -> datetime | None:
    # Older clients omit this field. Sleep is anchored at the start of the interval.
    if not body.occurred:
        return None
    try:
        when = datetime.fromisoformat(body.occurred)
        if when.tzinfo is None:
            raise ValueError
        when = when.astimezone(UTC)
    except (ValueError, OverflowError):
        raise HTTPException(422, "invalid_input") from None
    latest = now - timedelta(minutes=body.quantity) if body.category == "sleep" else now
    if when > latest:
        raise HTTPException(409, "care_time")
    return when


@router.post("/entries", operation_id="changeBasicCare")
def change_basic(body: BasicCareChange, current: Current, db: DB) -> BasicCareBoard:
    kid, tie, now = resolve(db, current, body)
    if tie and not tie.basic_enabled:
        raise HTTPException(403, "care_disabled")
    if tie and tie.basic_revision != body.revision:
        raise HTTPException(409, "care_changed")
    actor = current[1].account_id
    author = current[2].nickname
    table = TYPES[body.category]
    family = body.family_id
    child = kid.person_id
    target = f"basic:{body.ref}"
    if body.action == "add":
        if body.record_id or body.version:
            raise HTTPException(422, "invalid_input")
        values = fields(body)
        when = occurrence(body, now)
        old = db.scalar(select(table).filter_by(author_id=actor, request_id=body.request_id))
        if old:
            if (
                (old.family_id, old.child_id, old.target) != (family, child, target)
                or (when is not None and when != old.occurred)
                or any(getattr(old, k) != v for k, v in values.items())
                or (
                    table is SleepStart
                    and old.ended - old.occurred != timedelta(minutes=body.quantity)
                )
            ):
                raise HTTPException(409, "request_changed")
        else:
            if table is SleepStart:
                duration = timedelta(minutes=body.quantity)
                when = when or now - duration
                values.update(
                    ended=when + duration,
                    end_recorded=now,
                    end_actor=actor,
                    end_author=author,
                    end_target=target,
                    end_request=body.request_id,
                )
            elif table is Feeding:
                values.update(feeder="", merged_into="")
            db.add(
                table(
                    family_id=family,
                    child_id=child,
                    author_id=actor,
                    author=author,
                    target=target,
                    request_id=body.request_id,
                    recorded=now,
                    occurred=when or now,
                    **values,
                )
            )
    else:
        try:
            rid = UUID(body.record_id)
        except ValueError:
            raise missing() from None
        row = db.scalar(
            select(table).filter_by(family_id=family, child_id=child, id=rid).with_for_update()
        )
        if row is None:
            raise missing()
        if row.author_id != actor or not row.target.startswith("basic:"):
            raise HTTPException(403, "not_author")
        if row.recorded.isoformat() != body.version:
            raise HTTPException(409, "care_changed")
        if body.action == "delete":
            db.delete(row)
        else:
            values = fields(body)
            when = occurrence(body, now)
            for key, value in values.items():
                setattr(row, key, value)
            if table is SleepStart:
                duration = timedelta(minutes=body.quantity)
                row.occurred = when or row.ended - duration
                row.ended = row.occurred + duration
                row.end_recorded = now
            elif when is not None:
                row.occurred = when
            row.recorded = now
    db.flush()
    result = board(db, body, kid, tie, actor)
    db.commit()
    return result
