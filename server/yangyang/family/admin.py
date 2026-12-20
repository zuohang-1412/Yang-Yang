from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from sqlalchemy import delete, select, update

from yangyang.care.models import CareGrant
from yangyang.children.models import ChildOrigin, ParentLink
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .elder_models import ElderInvitation, ElderLink
from .models import Family
from .models import Membership as M

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


class RosterPerson(Model):
    ref: UUID
    name: str
    child: bool
    candidate: bool
    mine: bool
    removable: bool


class Roster(Model):
    family_id: UUID
    name: str
    roster_version: int
    founder: bool
    people: list[RosterPerson]


class Rosters(Model):
    items: list[Roster]


class RosterChange(Model):
    family_id: UUID
    roster_version: int
    action: Literal["assign", "cancel", "remove"]
    target: UUID


def members(db, fid):
    return db.scalars(select(M).where(M.family_id == fid).order_by(M.joined_at, M.member_ref)).all()


def adult(db, m):
    # 本地样本仅模拟已确认的成年亲属，排除跨家绑定的儿童。
    p = db.get(Person, m.person_id)
    return (
        p.account_id
        and db.get(Account, p.account_id).active
        and not db.get(ChildOrigin, m.person_id)
        and not db.scalar(select(ParentLink).where(ParentLink.child_id == m.person_id))
    )


def delegated(db, m):
    return bool(
        m
        and adult(db, m)
        and db.scalar(
            select(M).where(
                M.family_id == m.family_id, M.manages_roster, M.delegate_ref == m.member_ref
            )
        )
    )


def describe(db, actor, rows):
    fid = actor.family_id
    assigned = {m.delegate_ref for m in rows if m.manages_roster}
    people = []
    for m in rows:
        pid = m.person_id
        kid = bool(
            db.scalar(
                select(ParentLink).where(ParentLink.family_id == fid, ParentLink.child_id == pid)
            )
        )
        eligible = bool(not m.manages_roster and adult(db, m))
        removable = bool(
            eligible
            and actor != m
            and m.member_ref not in assigned
            and db.scalar(
                select(ElderLink).where(ElderLink.family_id == fid, ElderLink.elder_id == pid)
            )
            and not db.scalar(
                select(ParentLink).where(ParentLink.family_id == fid, ParentLink.parent_id == pid)
            )
            and not db.scalar(
                select(CareGrant).where(CareGrant.family_id == fid, CareGrant.elder_id == pid)
            )
        )
        people.append(
            RosterPerson(
                ref=m.member_ref,
                name=db.get(Person, pid).nickname,
                child=kid,
                candidate=actor.manages_roster and eligible and m.member_ref not in assigned,
                mine=actor.delegate_ref == m.member_ref,
                removable=removable,
            )
        )
    return people


@router.get("/rosters", operation_id="myRosters")
def rosters(current: Current, db: DB) -> Rosters:
    items = []
    for h in db.scalars(
        select(Family)
        .join(M)
        .where(M.person_id == current[2].person_id)
        .order_by(Family.family_id)
        .with_for_update(read=True, of=Family)
    ):
        actor = db.get(M, (h.family_id, current[2].person_id))
        if actor and (actor.manages_roster or delegated(db, actor)):
            items.append(
                Roster(
                    family_id=h.family_id,
                    name=h.name,
                    roster_version=h.roster_version,
                    founder=actor.manages_roster,
                    people=describe(db, actor, members(db, h.family_id)),
                )
            )
    return Rosters(items=items)


@router.post("/rosters", operation_id="changeRoster")
def change(body: RosterChange, current: Current, db: DB) -> Rosters:
    fid = body.family_id
    h = db.get(Family, fid, with_for_update=True)
    actor = db.get(M, (fid, current[2].person_id))
    if not actor or not (
        actor.manages_roster or (body.action == "remove" and delegated(db, actor))
    ):
        raise HTTPException(404, "family_unavailable")
    if h.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    rows = members(db, fid)
    person = next((p for p in describe(db, actor, rows) if p.ref == body.target), None)
    if not person:
        raise HTTPException(409, "roster_changed")
    old = actor.delegate_ref
    if body.action == "assign" and person.candidate:
        actor.delegate_ref = body.target
    elif body.action == "cancel" and person.mine:
        actor.delegate_ref = None
    elif body.action == "remove" and person.removable:
        target = next(m for m in rows if m.member_ref == body.target)
        db.execute(
            delete(ElderLink).where(
                ElderLink.family_id == fid, ElderLink.elder_id == target.person_id
            )
        )
        # 旧的关联邀请不能在移除后把长辈重新加回名单。
        db.execute(
            update(ElderInvitation)
            .where(
                ElderInvitation.family_id == fid,
                ElderInvitation.recipient_id == db.get(Person, target.person_id).account_id,
                ElderInvitation.status == "pending",
            )
            .values(status="stale")
        )
        db.delete(target)
    else:
        raise HTTPException(409, "roster_changed")
    if old and old != actor.delegate_ref:
        previous = next(m for m in rows if m.member_ref == old)
        db.execute(
            update(ElderInvitation)
            .where(
                ElderInvitation.family_id == fid,
                ElderInvitation.sender_id == db.get(Person, previous.person_id).account_id,
                ElderInvitation.status == "pending",
            )
            .values(status="stale")
        )
    h.roster_version += 1
    db.commit()
    return rosters(current, db)
