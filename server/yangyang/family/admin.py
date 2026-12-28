import os
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from sqlalchemy import delete, func, or_, select, update

from yangyang.care.models import CareGrant
from yangyang.children.age_mode import completed_years
from yangyang.children.models import (
    ChildManager,
    ChildOrigin,
    HomeJoin,
    ParentInvitation,
    ParentLink,
    RegistrationConsent,
    SoloStart,
)
from yangyang.identity.api import DB, Current, StoredSample, cloud_owner
from yangyang.identity.models import Account, CloudSample, Person
from yangyang.identity.pool import pool
from yangyang.identity.schema import Model, Problem

from .elder_models import ElderInvitation, ElderLink
from .models import Family, Partnership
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
    can_rename: bool
    grants_name: bool
    people: list[RosterPerson]


class Rosters(Model):
    items: list[Roster]


class RosterChange(Model):
    proof: int = 0
    family_id: UUID
    roster_version: int
    action: Literal["assign", "cancel", "remove", "leave", "dissolve", "allow_name", "deny_name"]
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


def delegated(db, m, *, rename=False):
    return bool(
        m
        and adult(db, m)
        and db.scalar(
            select(M).where(
                M.family_id == m.family_id,
                M.manages_roster,
                M.delegate_ref == m.member_ref,
                M.grants_name if rename else True,
            )
        )
    )


class Departure(Model):
    family_id: UUID
    name: str
    roster_version: int
    target: UUID
    block: str
    can_dissolve: bool = False


class Departures(Model):
    items: list[Departure]


LAST_FOUNDER = "本家需保留一位建家人。"


def protection(db, m):
    fid = m.family_id
    # 只允许已独立的成年创始人核对自己新家的退出，不扩大原家权限。
    if not adult(db, m) and not (
        m.manages_roster
        and db.scalar(
            select(Partnership).where(
                Partnership.family_id == fid,
                or_(Partnership.first_id == m.person_id, Partnership.second_id == m.person_id),
            )
        )
        and (origin := db.get(ChildOrigin, m.person_id))
        and origin.birth_date
        and db.scalar(select(completed_years(origin.birth_date))) >= 18
        and (origin.transfer or {}).get("state") == "done"
        and not db.scalar(
            select(ChildManager).where(
                ChildManager.child_id == m.person_id,
                or_(ChildManager.ends_at.is_(None), ChildManager.ends_at > func.now()),
            )
        )
    ):
        return "儿童档案需由监护人另行核对，不能直接退出。"
    if db.scalar(
        select(Partnership).where(
            Partnership.family_id == fid,
            Partnership.ended_at.is_(None),
            or_(Partnership.first_id == m.person_id, Partnership.second_id == m.person_id),
        )
    ):
        return "请先解除情侣关系，再核对退家影响。"
    uid = db.get(Person, m.person_id).account_id
    if db.scalar(
        select(ChildManager)
        .join(M, M.person_id == ChildManager.child_id)
        .where(
            M.family_id == fid,
            ChildManager.account_id == uid,
            or_(ChildManager.ends_at.is_(None), ChildManager.ends_at > func.now()),
        )
        .with_for_update(of=ChildManager)
    ):
        return "请先移交或结束本家孩子的代管，再退出。"
    if m.manages_roster and not db.scalar(
        select(M).where(M.family_id == fid, M.manages_roster, M.person_id != m.person_id)
    ):
        return LAST_FOUNDER
    return ""


def can_dissolve(db, member, block):
    # Only a sole adult founder. Count actual members, including hidden children.
    return block == LAST_FOUNDER and not db.scalar(
        select(M.member_ref)
        .where(M.family_id == member.family_id, M.person_id != member.person_id)
        .limit(1)
    )


def check_departure(db, member, action):
    block = protection(db, member)
    if action == "dissolve":
        if not can_dissolve(db, member, block):
            raise HTTPException(409, "departure_blocked")
    elif block:
        raise HTTPException(409, "departure_blocked")


@router.get("/departures", operation_id="myDepartures")
def departures(current: Current, db: DB) -> Departures:
    return Departures(
        items=[
            Departure(
                family_id=h.family_id,
                name=h.name,
                roster_version=h.roster_version,
                target=m.member_ref,
                block=(block := protection(db, m)),
                can_dissolve=can_dissolve(db, m, block),
            )
            for h, m in db.execute(
                select(Family, M)
                .join(M)
                .where(M.person_id == current[2].person_id)
                .order_by(Family.family_id)
                .with_for_update(read=True, of=Family)
            )
        ]
    )


def depart(db, target, action="leave"):
    fid, pid = target.family_id, target.person_id
    uid = db.get(Person, pid).account_id
    check_departure(db, target, action)
    if target.delegate_ref:
        delegate = db.scalar(
            select(Person.account_id).join(M).where(M.member_ref == target.delegate_ref)
        )
        db.execute(
            update(ElderInvitation)
            .where(
                ElderInvitation.family_id == fid,
                ElderInvitation.sender_id == delegate,
                ElderInvitation.status == "pending",
            )
            .values(status="stale")
        )
    db.execute(
        update(M)
        .where(M.family_id == fid, M.delegate_ref == target.member_ref)
        .values(delegate_ref=None, grants_name=False)
    )
    db.execute(
        update(ElderInvitation)
        .where(
            ElderInvitation.family_id == fid,
            ElderInvitation.recipient_id == uid,
            ElderInvitation.status == "accepted",
        )
        .values(status="stale")
    )
    for invite in (ElderInvitation, ParentInvitation):
        db.execute(
            update(invite)
            .where(
                invite.family_id == fid,
                invite.status == "pending",
                or_(invite.sender_id == uid, invite.recipient_id == uid),
            )
            .values(status="stale")
        )
    db.execute(
        update(HomeJoin)
        .where(
            HomeJoin.family_id == fid,
            HomeJoin.status.in_(["invited", "review"]),
            or_(HomeJoin.sender == uid, HomeJoin.recipient == uid),
        )
        .values(status="stale")
    )
    db.execute(
        update(CareGrant)
        .where(
            CareGrant.family_id == fid,
            CareGrant.status.in_(["pending", "accepted"]),
            or_(CareGrant.sender_id == uid, CareGrant.recipient_id == uid),
        )
        .values(status="revoked", revoked_at=func.now())
    )
    db.execute(delete(ElderLink).where(ElderLink.family_id == fid, ElderLink.elder_id == pid))
    db.execute(delete(ParentLink).where(ParentLink.family_id == fid, ParentLink.parent_id == pid))
    db.execute(
        delete(Partnership).where(
            Partnership.family_id == fid,
            or_(Partnership.first_id == pid, Partnership.second_id == pid),
        )
    )
    db.delete(target)


def dissolve(db, home):
    fid = home.family_id
    db.flush()
    if db.scalar(select(M.member_ref).where(M.family_id == fid).limit(1)):
        raise HTTPException(409, "roster_changed")
    db.execute(
        update(HomeJoin)
        .where(HomeJoin.family_id == fid, HomeJoin.status.in_(["invited", "review"]))
        .values(status="stale")
    )
    db.execute(
        update(RegistrationConsent)
        .where(
            RegistrationConsent.family_id == fid,
            RegistrationConsent.used_at.is_(None),
            RegistrationConsent.revoked_at.is_(None),
        )
        .values(revoked_at=func.now())
    )
    # Keep an unnamed reference only when historical consent or join records need it.
    if any(
        db.scalar(select(model.family_id).where(model.family_id == fid).limit(1))
        for model in (RegistrationConsent, SoloStart, HomeJoin)
    ):
        home.name = ""
    else:
        db.delete(home)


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
            and not protection(db, m)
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
                    can_rename=actor.manages_roster or delegated(db, actor, rename=True),
                    grants_name=actor.grants_name,
                    people=describe(db, actor, members(db, h.family_id)),
                )
            )
    return Rosters(items=items)


class ExitPlan(Model):
    owner: str
    files: list[StoredSample]
    used: int
    before: int
    after: int
    stamp: str
    handover: bool


def exit_plan(db, current, body):
    account = current[1]
    view, limit = pool(db, account)
    rows = db.scalars(
        select(CloudSample)
        .where(CloudSample.owner == account.account_id)
        .order_by(CloudSample.sample)
    ).all()
    if rows:
        cloud_owner(current)
    files = [
        StoredSample(sample=r.sample, checksum=sha256(r.content.encode()).hexdigest()) for r in rows
    ]
    ref = str(body.target)
    loses = any(
        not s.manager and s.status == "active" and s.key.endswith("/" + ref) for s in view.slots
    )
    stamp = sha256(
        str(
            (
                body.family_id,
                body.action,
                db.get(Family, body.family_id).name,
                body.target,
                body.roster_version,
                current[0].scope_id,
                sorted((s.key, s.status, s.gb, s.version) for s in view.slots if ref in s.key),
                sorted(
                    (b.key, b.status, b.version)
                    for b in view.bills
                    if ref in b.key and b.status != "ready"
                ),
                [(t.extra, t.expires, t.cancelled) for t in view.terms],
                limit,
                files,
                [r.sample for r in rows if r.held],
            )
        ).encode()
    ).hexdigest()
    plan = ExitPlan(
        owner=view.owner,
        files=files,
        used=sum(r.size_bytes for r in rows if not r.held),
        before=limit,
        after=5000 if loses else limit,
        stamp=stamp,
        handover=any(ref in b.key for b in view.bills if b.status != "ready"),
    )
    proof = sha256(stamp.encode())
    for row in rows:
        proof.update(row.content.encode())
    return (
        plan,
        int(proof.hexdigest()[:15], 16) + 1,
        bool(rows or view.slots or view.terms or view.bills),
    )


@router.post("/departures/preview", operation_id="previewExit")
def preview_exit(body: RosterChange, current: Current, db: DB) -> ExitPlan:
    home = db.get(Family, body.family_id, with_for_update=True)
    actor = db.get(M, (body.family_id, current[2].person_id))
    if (
        body.action not in ("leave", "dissolve")
        or not actor
        or actor.member_ref != body.target
        or home.roster_version != body.roster_version
    ):
        raise HTTPException(409, "roster_changed")
    check_departure(db, actor, body.action)
    plan, _, _ = exit_plan(db, current, body)
    return plan


@router.post("/rosters", operation_id="changeRoster")
def change(body: RosterChange, current: Current, db: DB) -> Rosters:
    fid = body.family_id
    h = db.get(Family, fid, with_for_update=True)
    actor = db.get(M, (fid, current[2].person_id))
    if not actor or not (
        body.action == "leave"
        or actor.manages_roster
        or (body.action == "remove" and delegated(db, actor))
    ):
        raise HTTPException(404, "family_unavailable")
    if h.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    if body.action in ("leave", "dissolve"):
        if actor.member_ref != body.target:
            raise HTTPException(409, "roster_changed")
        check_departure(db, actor, body.action)
        _, proof, required = exit_plan(db, current, body)
        if (body.action == "dissolve" or body.proof or required) and proof != body.proof:
            raise HTTPException(409, "preview_changed")
    rows = members(db, fid)
    person = next((p for p in describe(db, actor, rows) if p.ref == body.target), None)
    if not person:
        raise HTTPException(409, "roster_changed")
    old = actor.delegate_ref
    if body.action == "assign" and person.candidate:
        actor.delegate_ref = body.target
        actor.grants_name = False
    elif body.action in ("allow_name", "deny_name") and person.mine:
        actor.grants_name = body.action == "allow_name"
    elif body.action == "cancel" and person.mine:
        actor.delegate_ref = None
        actor.grants_name = False
    elif body.action == "remove" and person.removable:
        depart(db, next(m for m in rows if m.member_ref == body.target))
    elif body.action in ("leave", "dissolve"):
        depart(db, actor, body.action)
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
    if body.action == "dissolve":
        dissolve(db, h)
    db.commit()
    return rosters(current, db)


class FamilyRename(Model):
    family_id: UUID
    roster_version: int
    previous_name: str
    name: str


@router.post("/rosters/name", operation_id="renameFamily")
def rename_family(body: FamilyRename, current: Current, db: DB) -> Rosters:
    h = db.get(Family, body.family_id, with_for_update=True)
    actor = db.get(M, (body.family_id, current[2].person_id))
    if not actor or not (actor.manages_roster or delegated(db, actor, rename=True)):
        raise HTTPException(404, "family_unavailable")
    if h.roster_version != body.roster_version or h.name != body.previous_name:
        raise HTTPException(409, "roster_changed")
    name = body.name.strip()
    if not 1 <= len(name) <= 32 or not name.isprintable():
        raise HTTPException(422, "invalid_family_name")
    h.name = name
    db.commit()
    return rosters(current, db)


class PreferencePolicy(Model):
    owner: str
    allowed: bool


@router.get("/preference-policy", operation_id="preferencePolicy")
def preference_policy(current: Current, db: DB) -> PreferencePolicy:
    owner = current[1].public_id
    fixtures = os.getenv("YY_MOCK_ADULT_IDS", "").split(",")
    return PreferencePolicy(owner=owner, allowed=owner in fixtures and bool(adult(db, current[2])))


class LocalFamily(Model):
    family_id: UUID
    member: UUID
    name: str
    names: str


class LocalFamilies(Model):
    items: list[LocalFamily]


@router.get("/spaces", operation_id="localFamilies")
def local_families(current: Current, db: DB) -> LocalFamilies:
    result = []
    for home, actor in db.execute(
        select(Family, M)
        .join(M)
        .where(M.person_id == current[2].person_id)
        .order_by(Family.family_id)
        .with_for_update(read=True, of=Family)
    ):
        names = [current[2].nickname]
        if actor.manages_roster or delegated(db, actor):
            names = [p.name for p in describe(db, actor, members(db, home.family_id))]
        result.append(
            LocalFamily(
                family_id=home.family_id,
                member=actor.member_ref,
                name=home.name,
                names="、".join(names),
            )
        )
    return LocalFamilies(items=result)


class ChatEligibility(Model):
    owner: str
    eligible: bool


@router.get("/me/chat-eligibility", operation_id="chatEligibility")
def chat_eligibility(current: Current, db: DB) -> ChatEligibility:
    # Exclude linked child profiles, including those in another household.
    # This check alone does not establish age. The user must separately opt in.
    return ChatEligibility(owner=current[1].public_id, eligible=bool(adult(db, current[2])))
