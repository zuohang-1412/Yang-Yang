import hmac
from typing import Literal

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import ChildManager, GrowthEntry
from .parents import valid_manager

router = APIRouter(prefix="/v1", responses={422: {"model": Problem}, 409: {"model": Problem}})
Activity = Literal["walk", "read"]


class GrowthRecord(Model):
    activity: Activity
    created_at: str


class GrowthCard(Model):
    family: str
    child: str
    viewers: str
    shared: bool
    ticket: str
    entries: list[GrowthRecord]


class GrowthList(Model):
    items: list[GrowthCard]


class GrowthInput(Model):
    ticket: str
    activity: Activity


class GrowthResult(Model):
    saved: bool


def scopes(db, actor, key):
    adult = aliased(Membership)
    who = aliased(Person)
    rows = db.execute(
        select(Membership, Family, Person.nickname, adult.member_ref)
        .select_from(Membership)
        .join(Family, Family.family_id == Membership.family_id)
        .join(Person, Person.person_id == Membership.person_id)
        .join(adult, adult.family_id == Family.family_id)
        .join(who, who.person_id == adult.person_id)
        .join(ChildManager, ChildManager.child_id == Membership.person_id)
        .where(who.account_id == actor, ChildManager.account_id == actor)
        .order_by(Membership.person_id, Membership.family_id)
        .with_for_update(read=True, of=[Membership, adult, Family])
    )
    for member, home, name, viewer in rows:
        kid = member.person_id
        managers = db.scalars(
            select(ChildManager)
            .where(ChildManager.child_id == kid)
            .order_by(ChildManager.account_id)
            .with_for_update(read=True)
        ).all()
        now = db.scalar(select(func.clock_timestamp()))
        active = [m for m in managers if valid_manager(m, now)]
        if not any(m.account_id == actor for m in active):
            continue
        # 任一代管人交接都会改变同一孩子在各家的凭据。
        snapshot = [
            (m.account_id, m.authorization_ref, m.role, m.starts_at, m.ends_at) for m in active
        ]
        viewers = db.execute(
            select(Person.nickname, Membership.member_ref, Person.account_id)
            .select_from(Membership)
            .join(Person, Person.person_id == Membership.person_id)
            .join(Account, Account.account_id == Person.account_id)
            .where(
                Membership.family_id == home.family_id,
                Account.active,
                Person.account_id.in_([m.account_id for m in active]),
            )
            .order_by(Membership.member_ref)
        ).all()
        audience = "、".join(
            "我" if uid == actor else f"{nick}（{str(ref)[-6:]}）" for nick, ref, uid in viewers
        )
        data = (
            "growth-v1",
            actor,
            viewer,
            member.member_ref,
            home.roster_version,
            kid,
            snapshot,
            audience,
        )
        ticket = hmac.digest(key, repr(data).encode(), "sha256").hex()
        yield member, home, name, ticket, audience


@router.get("/growth", operation_id="myGrowth")
def growth(request: Request, current: Current, db: DB) -> GrowthList:
    items = []
    for member, home, name, ticket, audience in scopes(
        db, current[1].account_id, request.app.state.key
    ):
        count = db.scalar(
            select(func.count())
            .select_from(Membership)
            .where(Membership.person_id == member.person_id)
        )
        entries = db.scalars(
            select(GrowthEntry)
            .where(GrowthEntry.member_ref == member.member_ref)
            .order_by(GrowthEntry.created_at.desc(), GrowthEntry.entry_id)
            .limit(20)
        ).all()
        items.append(
            GrowthCard(
                family=f"{home.name} · {str(member.member_ref)[-6:]}",
                child=name,
                viewers=audience,
                shared=count > 1,
                ticket=ticket,
                entries=[
                    GrowthRecord(activity=e.activity, created_at=e.created_at.isoformat())
                    for e in entries
                ],
            )
        )
    return GrowthList(items=items)


@router.post("/growth", operation_id="addGrowth")
def add_growth(body: GrowthInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if hmac.compare_digest(body.ticket.encode(), ticket.encode()):
            db.add(GrowthEntry(member_ref=member.member_ref, author=actor, activity=body.activity))
            db.commit()
            return GrowthResult(saved=True)
    raise HTTPException(409, "growth_unavailable")
