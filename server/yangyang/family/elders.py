from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import func, select, update
from sqlalchemy.orm import Session, aliased

from yangyang.children.eligibility import independent_adults
from yangyang.children.models import ParentInvitation, ParentLink
from yangyang.identity.api import DB, Current, profile
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem, Profile

from .admin import adult, delegated
from .elder_models import ElderInvitation as Invite
from .elder_models import ElderLink, invitation_tail
from .models import Family, Membership

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})
Role = Literal[
    "maternal_grandmother", "maternal_grandfather", "paternal_grandfather", "paternal_grandmother"
]


class ElderCandidate(Model):
    family_id: UUID
    child_ref: UUID
    roster_version: int = Field(ge=1)
    yangyang_id: str = Field(pattern=r"^YY[0-9]{10}$")
    role: Role


class ElderRequest(ElderCandidate):
    request_id: UUID


class ElderDecision(Model):
    invitation_id: UUID
    decision: Literal["accept", "withdraw", "decline"]


class ElderInvitation(Model):
    invitation_id: UUID
    direction: Literal["sent", "received"]
    other: Profile
    family_name: str
    child_name: str
    role: Role
    status: Literal["pending", "accepted", "declined", "withdrawn", "expired", "stale"]
    expires_at: datetime


class ElderList(Model):
    items: list[ElderInvitation]


def live_link():
    return (
        select(ElderLink)
        .join(Person, Person.person_id == ElderLink.elder_id)
        .where(
            ElderLink.invitation_id == Invite.invitation_id,
            ElderLink.family_id == Invite.family_id,
            ElderLink.child_id == Invite.child_id,
            Person.account_id == Invite.recipient_id,
        )
        .correlate(Invite)
        .exists()
    )


def view(invite, actor, other, home, child, now, linked):
    status = invite.status
    if status == "accepted" and not linked:
        status = "stale"
    if status == "pending" and now >= invite.expires_at:
        status = "expired"
    # 已结束且未加入的邀请不能持续读取原家庭与孩子的最新名称。
    visible = actor == invite.sender_id or status in ("pending", "accepted")
    return ElderInvitation(
        invitation_id=invite.invitation_id,
        direction="sent" if actor == invite.sender_id else "received",
        other=other,
        family_name=home.name if visible else "",
        child_name=child.nickname if visible else "",
        role=invite.role,
        status=status,
        expires_at=invite.expires_at,
    )


@router.get("/elder-invitations", operation_id="myElderInvitations")
def inbox(current: Current, db: DB) -> ElderList:
    actor = current[1].account_id
    other, child = aliased(Person), aliased(Person)
    # 发件箱与名单权限同时失效。仅保留成员身份不能继续查看发出的邀请。
    founder = aliased(Membership)
    allowed = Membership.manages_roster
    if adult(db, current[2]):
        allowed = (
            allowed
            | select(founder)
            .where(
                founder.family_id == Membership.family_id,
                founder.manages_roster,
                founder.delegate_ref == Membership.member_ref,
            )
            .exists()
        )
    rows = db.execute(
        select(Invite, Account, other, Family, child, func.statement_timestamp(), live_link())
        .select_from(Invite)
        .join(
            Account,
            ((Invite.sender_id == actor) & (Invite.recipient_id == Account.account_id))
            | ((Invite.recipient_id == actor) & (Invite.sender_id == Account.account_id)),
        )
        .join(other, other.account_id == Account.account_id)
        .join(Family, Family.family_id == Invite.family_id)
        .join(child, child.person_id == Invite.child_id)
        .where(
            Account.active,
            (Invite.recipient_id == actor)
            | Invite.family_id.in_(
                select(Membership.family_id).where(
                    Membership.person_id == current[2].person_id, allowed
                )
            ),
        )
        .order_by(Invite.created_at.desc(), Invite.invitation_id)
    )
    return ElderList(
        items=[
            view(i, actor, profile(a, p), family, kid, now, linked)
            for i, a, p, family, kid, now, linked in rows
        ]
    )


def lock_people(db: Session, sender_id: UUID, target: str | UUID):
    condition = (
        Account.public_id == target if isinstance(target, str) else Account.account_id == target
    )
    people = db.execute(
        select(Account, Person)
        .join(Person)
        .where(Account.active, (Account.account_id == sender_id) | condition)
        .order_by(Account.account_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    senders = [pair for pair in people if pair[0].account_id == sender_id]
    if len(people) != 2 or not senders:
        raise HTTPException(404, "elder_unavailable")
    return senders[0], next(pair for pair in people if pair[0].account_id != sender_id)


def household(db, sender, family_id, *, child_ref=None, child_id=None):
    home = db.scalar(select(Family).where(Family.family_id == family_id).with_for_update())
    access = db.get(Membership, (family_id, sender.person_id), with_for_update=True)
    clause = (
        Membership.member_ref == child_ref
        if child_ref is not None
        else Membership.person_id == child_id
    )
    kid = db.scalar(
        select(Person)
        .join(Membership)
        .where(
            Membership.family_id == family_id,
            clause,
            select(ParentLink)
            .where(ParentLink.family_id == family_id, ParentLink.child_id == Person.person_id)
            .exists(),
        )
        .with_for_update()
    )
    return home, kid, access and (access.manages_roster or delegated(db, access))


def eligible(db, home, kid, other):
    if not independent_adults(db, other):
        return False
    if db.get(ParentLink, (home.family_id, kid.person_id, other.person_id)) or db.get(
        ElderLink, (home.family_id, kid.person_id, other.person_id)
    ):
        return False
    existing = db.get(Membership, (home.family_id, other.person_id))
    if not existing:
        return True
    # 已确认的长辈可为另一个孩子单独建立关系，复用同一个成员位置。
    return bool(
        db.scalar(
            select(ElderLink).where(
                ElderLink.family_id == home.family_id, ElderLink.elder_id == other.person_id
            )
        )
    )


def participants(db, current, body):
    actor = current[1]
    if body.yangyang_id == actor.public_id:
        raise HTTPException(409, "self_invitation")
    (_, sender), recipient = lock_people(db, actor.account_id, body.yangyang_id)
    home, kid, allowed = household(db, sender, body.family_id, child_ref=body.child_ref)
    if not home or not allowed or not kid:
        raise HTTPException(404, "family_unavailable")
    return home, kid, recipient


def available(db, home, kid, other, body):
    if home.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    if not eligible(db, home, kid, other):
        raise HTTPException(409, "elder_ineligible")


@router.post("/elder-candidates", operation_id="lookupElder")
def lookup(body: ElderCandidate, current: Current, db: DB) -> Profile:
    home, kid, other = participants(db, current, body)
    available(db, home, kid, other[1], body)
    return profile(*other)


@router.post("/elder-invitations", operation_id="inviteElder")
def send(body: ElderRequest, current: Current, db: DB) -> ElderInvitation:
    actor = current[1].account_id
    home, kid, other = participants(db, current, body)
    recipient = other[0].account_id
    prior = db.scalar(
        select(Invite).where(Invite.sender_id == actor, Invite.request_id == body.request_id)
    )
    now = db.scalar(select(func.clock_timestamp()))
    if prior:
        if (prior.family_id, prior.child_id, prior.recipient_id, prior.role) != (
            home.family_id,
            kid.person_id,
            recipient,
            body.role,
        ):
            raise HTTPException(409, "request_conflict")
        linked = db.scalar(
            select(live_link())
            .select_from(Invite)
            .where(Invite.invitation_id == prior.invitation_id)
        )
        return view(prior, actor, profile(*other), home, kid, now, linked)
    available(db, home, kid, other[1], body)
    pending = db.scalar(
        select(Invite)
        .where(
            Invite.family_id == home.family_id,
            Invite.child_id == kid.person_id,
            Invite.recipient_id == recipient,
            Invite.status == "pending",
        )
        .with_for_update()
    )
    if pending:
        if pending.expires_at > now:
            raise HTTPException(409, "already_invited")
        pending.status = "expired"
        db.flush()
    invitation = Invite(
        family_id=home.family_id,
        child_id=kid.person_id,
        role=body.role,
        sender_id=actor,
        recipient_id=recipient,
        request_id=body.request_id,
        created_at=now,
        expires_at=now + timedelta(days=7),
    )
    db.add(invitation)
    db.flush()
    result = view(invitation, actor, profile(*other), home, kid, now, False)
    db.commit()
    return result


@router.post("/elder-invitations/decisions", operation_id="decideElder")
def decide(body: ElderDecision, current: Current, db: DB) -> ElderInvitation:
    actor = current[1].account_id
    withdrawing = body.decision == "withdraw"
    role = Invite.sender_id if withdrawing else Invite.recipient_id
    parties = db.execute(
        select(Invite.sender_id, Invite.recipient_id).where(
            Invite.invitation_id == body.invitation_id, role == actor
        )
    ).one_or_none()
    if not parties:
        raise HTTPException(404, "invitation_unavailable")
    sender, recipient = lock_people(db, *parties)
    # 与发邀请、取消委托保持相同锁序，避免双方分别等待家庭和邀请。
    fid = db.scalar(select(Invite.family_id).where(Invite.invitation_id == body.invitation_id))
    db.get(Family, fid, with_for_update=True)
    invite = db.get(Invite, body.invitation_id, with_for_update=True)
    family, kid, allowed = household(db, sender[1], invite.family_id, child_id=invite.child_id)
    now = db.scalar(select(func.clock_timestamp()))
    terminal = {"accept": "accepted", "decline": "declined", "withdraw": "withdrawn"}[body.decision]
    if withdrawing and not allowed:
        raise HTTPException(409, "invitation_unavailable")
    if invite.status == "pending" and invite.expires_at <= now:
        invite.status = "expired"
        db.commit()
        raise HTTPException(409, "invitation_expired")
    if invite.status not in ("pending", terminal) or not family or not kid:
        raise HTTPException(409, "invitation_unavailable")
    if invite.status == "accepted" and not db.scalar(
        select(live_link()).select_from(Invite).where(Invite.invitation_id == invite.invitation_id)
    ):
        raise HTTPException(409, "invitation_unavailable")
    if terminal == "accepted" and invite.status == "pending":
        elder = recipient[1]
        if not allowed or not eligible(db, family, kid, elder):
            invite.status = "stale"
            db.commit()
            raise HTTPException(409, "invitation_unavailable")
        if not db.get(Membership, (family.family_id, elder.person_id)):
            db.add(
                Membership(
                    family_id=family.family_id, person_id=elder.person_id, manages_roster=False
                )
            )
            db.flush()
        db.add(
            ElderLink(
                family_id=family.family_id,
                child_id=kid.person_id,
                elder_id=elder.person_id,
                invitation_id=invite.invitation_id,
            )
        )
        # 同一人在本家庭不能同时占用长辈与家长位置。双方账号和家庭已锁定。
        db.execute(
            update(ParentInvitation)
            .where(
                ParentInvitation.family_id == family.family_id,
                ParentInvitation.recipient_id == elder.account_id,
                ParentInvitation.status == "pending",
                ParentInvitation.kind == "parent",
            )
            .values(status="stale")
        )
        family.roster_version += 1
    invite.status = terminal
    result = view(
        invite, actor, profile(*(recipient if withdrawing else sender)), family, kid, now, True
    )
    db.commit()
    return result


class ElderTie(Model):
    relation_id: str = ""
    child_name: str
    role: Role
    inviter_nickname: str
    invitation_tail: str


class ElderFamily(Model):
    family_id: str = ""
    family_name: str
    ties: list[ElderTie]


class ElderFamilies(Model):
    items: list[ElderFamily]


@router.get("/elder-families", operation_id="myElderFamilies")
def my_elder_families(current: Current, db: DB) -> ElderFamilies:
    _, actor, person = current
    # 只读本人已确认的关系，用内部家庭键分组。同名家庭不能按名称合并。
    child, inviter = aliased(Person), aliased(Person)
    rows = db.execute(
        select(
            Family.family_id,
            Family.name,
            child.nickname,
            Invite.role,
            inviter.nickname,
            ElderLink.invitation_id,
        )
        .select_from(ElderLink)
        .join(
            Invite,
            (Invite.invitation_id == ElderLink.invitation_id)
            & (Invite.family_id == ElderLink.family_id)
            & (Invite.child_id == ElderLink.child_id),
        )
        .join(Family, Family.family_id == ElderLink.family_id)
        .join(child, child.person_id == ElderLink.child_id)
        .join(inviter, inviter.account_id == Invite.sender_id)
        .where(
            ElderLink.elder_id == person.person_id,
            Invite.recipient_id == actor.account_id,
            Invite.status == "accepted",
        )
        .order_by(
            Family.created_at.desc(),
            Family.family_id,
            ElderLink.confirmed_at,
            ElderLink.invitation_id,
        )
    )
    groups: dict[UUID, ElderFamily] = {}
    for family_id, name, kid, role, sender, invitation in rows:
        if family_id not in groups:
            groups[family_id] = ElderFamily(family_id=str(family_id), family_name=name, ties=[])
        groups[family_id].ties.append(
            ElderTie(
                relation_id=str(invitation),
                child_name=kid,
                role=role,
                inviter_nickname=sender,
                invitation_tail=invitation_tail(invitation),
            )
        )
    return ElderFamilies(items=list(groups.values()))
