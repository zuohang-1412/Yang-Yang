from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import or_, select

from yangyang.identity.api import DB, Current, profile
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem, Profile

from .models import Invitation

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
    status: Literal["pending"]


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
            Account.active,
        )
        .order_by(Invitation.created_at.desc())
    )
    return InvitationList(items=[view(i, actor, profile(a, p)) for i, a, p in db.execute(query)])
