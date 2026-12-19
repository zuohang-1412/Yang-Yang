from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import or_, select
from sqlalchemy.orm import Session

from yangyang.identity.api import DB, Current, profile
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem, Profile

from .models import Family, Invitation, Membership, Partnership

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


class PartnerLookup(Model):
    yangyang_id: str = Field(pattern=r"^YY[0-9]{10}$")


class PartnerRequest(PartnerLookup):
    request_id: UUID
    intent: Literal["new_family"]


class PartnerInvitation(Model):
    invitation_id: UUID
    direction: Literal["sent", "received"]
    partner: Profile
    intent: Literal["new_family"]
    status: Literal["pending", "accepted"]


class InvitationList(Model):
    items: list[PartnerInvitation]


def target(db, actor, public_id, *, lock=False):
    if actor.public_id == public_id:
        raise HTTPException(409, "self_invitation")
    stmt = (
        select(Account, Person).join(Person).where(Account.active, Account.public_id == public_id)
    )
    if lock:
        stmt = stmt.with_for_update(key_share=True)
    row = db.execute(stmt).one_or_none()
    if not row:
        raise HTTPException(404, "partner_unavailable")
    return row


@router.post("/partner-candidates", operation_id="lookupPartner")
def lookup(body: PartnerLookup, current: Current, db: DB) -> Profile:
    return profile(*target(db, current[1], body.yangyang_id))


def view(invite, actor_id, partner):
    return PartnerInvitation(
        invitation_id=invite.invitation_id,
        direction="sent" if invite.sender_id == actor_id else "received",
        partner=partner,
        intent=invite.intent,
        status=invite.status,
    )


@router.post("/partner-invitations", operation_id="invitePartner")
def invite_partner(body: PartnerRequest, current: Current, db: DB) -> PartnerInvitation:
    actor = current[1]
    # 交叉请求按固定顺序锁定两个账号，检查和写入在同一事务完成。
    pair = db.scalars(
        select(Account)
        .where(or_(Account.account_id == actor.account_id, Account.public_id == body.yangyang_id))
        .order_by(Account.account_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    if not actor.active:
        raise HTTPException(401, "sign_in_required")
    other, person = target(db, actor, body.yangyang_id, lock=True)
    partner = profile(other, person)
    prior = db.scalar(
        select(Invitation).where(
            Invitation.sender_id == actor.account_id, Invitation.request_id == body.request_id
        )
    )
    if prior:
        if prior.recipient_id != other.account_id or prior.intent != body.intent:
            raise HTTPException(409, "request_conflict")
        return view(prior, actor.account_id, partner)
    if db.get(Partnership, tuple(sorted((current[2].person_id, person.person_id)))):
        raise HTTPException(409, "already_partners")
    ids = [account.account_id for account in pair]
    pending = db.scalar(
        select(Invitation).where(
            Invitation.sender_id.in_(ids),
            Invitation.recipient_id.in_(ids),
            Invitation.status == "pending",
        )
    )
    if pending:
        if pending.sender_id == actor.account_id:
            raise HTTPException(409, "already_invited")
        return view(pending, actor.account_id, partner)
    invite = Invitation(
        sender_id=actor.account_id,
        recipient_id=other.account_id,
        request_id=body.request_id,
        intent=body.intent,
    )
    db.add(invite)
    db.flush()
    result = view(invite, actor.account_id, partner)
    db.commit()
    return result


@router.get("/partner-invitations", operation_id="myInvitations")
def invitations(current: Current, db: DB) -> InvitationList:
    actor = current[1].account_id
    query = (
        select(Invitation, Account, Person)
        .select_from(Invitation)
        .join(
            Account,
            or_(
                Invitation.sender_id == Account.account_id,
                Invitation.recipient_id == Account.account_id,
            ),
        )
        .join(Person, Person.account_id == Account.account_id)
        .where(
            or_(Invitation.sender_id == actor, Invitation.recipient_id == actor),
            Account.account_id != actor,
            Invitation.status == "pending",
            Account.active,
        )
        .order_by(Invitation.created_at.desc())
    )
    return InvitationList(items=[view(i, actor, profile(a, p)) for i, a, p in db.execute(query)])


class InvitationAction(Model):
    invitation_id: UUID


class FamilyMember(Model):
    profile: Profile
    relation: Literal["me", "partner"]


class FamilyOverview(Model):
    family_id: UUID
    name: str
    members: list[FamilyMember]


class FamilyList(Model):
    items: list[FamilyOverview]


def overview(home: Family, me: Profile, partner: Profile) -> FamilyOverview:
    return FamilyOverview(
        family_id=home.family_id,
        name=home.name,
        members=[
            FamilyMember(profile=me, relation="me"),
            FamilyMember(profile=partner, relation="partner"),
        ],
    )


@router.get("/families", operation_id="myFamilies")
def families(current: Current, db: DB) -> FamilyList:
    _, actor, person = current
    # 两个关系端点都通过成员外键约束。按当前档案限定家庭后，只读取对端的公开资料。
    stmt = (
        select(Family, Account, Person)
        .join_from(Family, Partnership, Partnership.family_id == Family.family_id)
        .join(
            Person,
            or_(
                Person.person_id == Partnership.first_id, Person.person_id == Partnership.second_id
            ),
        )
        .join(Account, Account.account_id == Person.account_id)
        .where(
            or_(
                Partnership.first_id == person.person_id, Partnership.second_id == person.person_id
            ),
            Person.person_id != person.person_id,
            Account.active,
        )
        .order_by(Family.created_at.desc())
    )
    me = profile(actor, person)
    return FamilyList(items=[overview(home, me, profile(a, p)) for home, a, p in db.execute(stmt)])


def lock_invitation(db: Session, invitation_id: UUID, actor: Account):
    # 先确定参与人，再按与发起邀请一致的顺序锁定账号，最后锁定邀请、重新读取状态。
    sender_id = db.scalar(
        select(Invitation.sender_id).where(
            Invitation.invitation_id == invitation_id, Invitation.recipient_id == actor.account_id
        )
    )
    if sender_id is None:
        raise HTTPException(404, "invitation_unavailable")
    accounts = db.execute(
        select(Account, Person)
        .join(Person)
        .where(Account.account_id.in_([sender_id, actor.account_id]))
        .order_by(Account.account_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    if not actor.active:
        raise HTTPException(401, "sign_in_required")
    if len(accounts) != 2 or not all(account.active for account, _ in accounts):
        raise HTTPException(409, "partner_unavailable")
    invite = db.scalar(
        select(Invitation)
        .where(
            Invitation.invitation_id == invitation_id,
            Invitation.sender_id == sender_id,
            Invitation.recipient_id == actor.account_id,
        )
        .with_for_update()
    )
    if invite is None:
        raise HTTPException(404, "invitation_unavailable")
    return invite, {a.account_id: (a, p) for a, p in accounts}


@router.post("/partner-invitations/accept", operation_id="acceptPartner")
def accept(body: InvitationAction, current: Current, db: DB) -> FamilyOverview:
    actor = current[1]
    invite, accounts = lock_invitation(db, body.invitation_id, actor)
    me = profile(*accounts[actor.account_id])
    other = profile(*accounts[invite.sender_id])
    first, second = sorted(p.person_id for _, p in accounts.values())
    link = db.get(Partnership, (first, second))
    if invite.status == "accepted" and link and link.invitation_id == invite.invitation_id:
        return overview(db.get(Family, link.family_id), me, other)
    if invite.status != "pending" or invite.intent != "new_family" or link:
        raise HTTPException(409, "invitation_unavailable")

    home = Family()
    db.add(home)
    db.flush()
    db.add_all(
        Membership(family_id=home.family_id, person_id=person_id, manages_roster=True)
        for person_id in (first, second)
    )
    db.flush()
    db.add(
        Partnership(
            first_id=first,
            second_id=second,
            family_id=home.family_id,
            invitation_id=invite.invitation_id,
        )
    )
    invite.status = "accepted"
    result = overview(home, me, other)
    db.commit()
    return result
