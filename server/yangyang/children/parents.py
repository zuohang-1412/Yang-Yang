from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import func, select, update
from sqlalchemy.orm import Session

from yangyang.family.elder_models import ElderInvitation
from yangyang.family.models import Family, Membership, Partnership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .eligibility import require_new_home
from .models import (
    ChildManager,
    ChildReviewCase,
    GuardianVerification,
    JointReviewer,
    ParentInvitation,
    ParentLink,
    SoloStart,
)

router = APIRouter(
    prefix="/v1/parent-invitations", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)
Purpose = Literal["parent", "joint_basic"]
Role = Literal["mother", "father"]
Status = Literal["pending", "accepted", "declined", "withdrawn", "expired", "stale"]


class ParentCandidate(Model):
    family_id: UUID
    roster_version: int = Field(ge=1)
    child_ref: UUID
    recipient_id: str = Field(pattern=r"^YY[0-9]{10}$")


class ParentRequest(ParentCandidate):
    request_id: UUID
    kind: Purpose


class ParentDecision(Model):
    invitation_id: UUID
    decision: Literal[
        "mother", "father", "withdraw", "decline", "accept_joint", "approve", "oppose"
    ]


class ParentResult(Model):
    invitation_id: UUID
    status: Status


class ParentNotice(Model):
    invitation_id: UUID
    kind: Purpose
    direction: Literal["sent", "received"]
    expires_at: datetime
    recipient_agreed: bool
    can_review: bool


def adults(
    db: Session, family_id: UUID, sender_id: UUID, recipient: str | UUID, *, partners_only=False
):
    # 固定顺序锁双方，再核对家庭。单独建家的家长可以邀请尚未加入的另一位家长。
    by_id = (
        Account.public_id == recipient
        if isinstance(recipient, str)
        else Account.account_id == recipient
    )
    rows = db.execute(
        select(Account, Person)
        .join(Person)
        .where(
            Account.active,
            (Account.account_id == sender_id) | by_id,
        )
        .order_by(Account.account_id)
        .with_for_update(of=(Account, Person))
        .execution_options(populate_existing=True)
    ).all()
    people = {a.account_id: p for a, p in rows}
    if len(people) != 2 or sender_id not in people:
        raise HTTPException(404, "family_unavailable")
    home = db.scalar(select(Family).where(Family.family_id == family_id).with_for_update())
    locked = db.scalars(
        select(Membership)
        .where(
            Membership.family_id == family_id,
            Membership.person_id.in_([p.person_id for p in people.values()]),
        )
        .order_by(Membership.person_id)
        .with_for_update()
    ).all()
    pair = db.get(
        Partnership, tuple(sorted(p.person_id for p in people.values())), with_for_update=True
    )
    sender = people[sender_id]
    other = next(p for aid, p in people.items() if aid != sender_id)
    if home and len(locked) == 2 and pair and not pair.ended_at and pair.family_id == family_id:
        return home, sender, other
    if (
        partners_only
        or not home
        or not any(m.person_id == sender.person_id and m.manages_roster for m in locked)
        or not db.scalar(
            select(SoloStart.consent_id).where(
                SoloStart.family_id == family_id, SoloStart.account_id == sender_id
            )
        )
    ):
        raise HTTPException(404, "family_unavailable")
    # 仅复用已确认的家长位置，避免把现有长辈或其他成员变成家长。
    if len(locked) == 2 and not db.scalar(
        select(ParentLink.child_id).where(
            ParentLink.family_id == family_id, ParentLink.parent_id == other.person_id
        )
    ):
        raise HTTPException(404, "family_unavailable")
    return home, sender, other


def lock_child(db, home, *, ref=None, kid=None):
    condition = Membership.member_ref == ref if ref is not None else Membership.person_id == kid
    child = db.scalar(
        select(Person)
        .join(Membership)
        .where(Membership.family_id == home.family_id, condition, Person.account_id.is_(None))
        .with_for_update()
    )
    if not child:
        raise HTTPException(404, "family_unavailable")
    return child.person_id


def valid_manager(manager, now):
    return (
        manager is not None
        and manager.suspended_at is None
        and manager.starts_at <= now
        and (manager.ends_at is None or manager.ends_at > now)
    )


def check_relationship(db, home, kid, sender, recipient, kind):
    primary = db.get(ChildManager, (kid, sender.account_id), with_for_update=True)
    if (
        not valid_manager(primary, db.scalar(select(func.clock_timestamp())))
        or primary.role != "primary"
        or not db.get(ParentLink, (home.family_id, kid, sender.person_id), with_for_update=True)
    ):
        return False
    related = db.get(ParentLink, (home.family_id, kid, recipient.person_id), with_for_update=True)
    if kind == "parent":
        return related is None and not db.scalar(
            select(ParentLink.parent_id).where(
                ParentLink.family_id == home.family_id,
                ParentLink.child_id == kid,
                ParentLink.parent_id != sender.person_id,
            )
        )
    existing = db.get(ChildManager, (kid, recipient.account_id), with_for_update=True)
    return related is not None and can_start_joint(
        existing, db.scalar(select(func.clock_timestamp()))
    )


def can_start_joint(existing, now):
    return existing is None or (
        existing.role == "joint"
        and existing.suspended_at is None
        and existing.ends_at is not None
        and existing.ends_at <= now
    )


def valid_guardian(proof, active, now):
    return (
        proof is not None
        and active
        and proof.state == "verified"
        and proof.verified_at <= now
        and (proof.valid_until is None or proof.valid_until > now)
    )


def guardian_versions(db, kid, *, lock=True):
    # 家庭概览只读。提交时仍锁定并重新核验监护资格和账号状态。
    query = (
        select(GuardianVerification, Account.active)
        .join(Account)
        .where(GuardianVerification.child_id == kid)
        .order_by(Account.account_id)
    )
    rows = db.execute(query.with_for_update() if lock else query).all()
    now = db.scalar(select(func.clock_timestamp()))
    versions = {}
    for g, active in rows:
        if g.state == "revoked":
            continue
        if not valid_guardian(g, active, now):
            return {}
        versions[g.account_id] = g.version
    return versions


def issue(db, home, kid, sender, recipient, request_id, kind, *, combined=False):
    now = db.scalar(select(func.clock_timestamp()))
    active = db.scalar(
        select(ParentInvitation)
        .where(
            ParentInvitation.family_id == home.family_id,
            ParentInvitation.child_id == kid,
            ParentInvitation.status == "pending",
        )
        .with_for_update()
    )
    if active:
        if active.expires_at > now:
            raise HTTPException(409, "already_invited")
        active.status = "expired"
        db.flush()
    versions = {}
    if kind == "joint_basic":
        if db.scalar(
            select(ChildReviewCase.case_id)
            .join(ParentInvitation)
            .where(
                ParentInvitation.child_id == kid,
                ParentInvitation.recipient_id == recipient.account_id,
                ChildReviewCase.closed_at.is_(None),
            )
        ):
            raise HTTPException(409, "review_pending")
        versions = guardian_versions(db, kid)
        if not versions:
            raise HTTPException(409, "guardians_required")
    invitation = ParentInvitation(
        family_id=home.family_id,
        child_id=kid,
        sender_id=sender.account_id,
        recipient_id=recipient.account_id,
        kind=kind,
        request_id=request_id,
        at_registration=combined,
        created_at=now,
        expires_at=now + timedelta(days=7),
    )
    db.add(invitation)
    db.flush()
    db.add_all(
        [
            JointReviewer(invitation_id=invitation.invitation_id, account_id=aid, version=v)
            for aid, v in versions.items()
        ]
    )
    return invitation


def prior_request(db, sender_id, request_id):
    return db.scalar(
        select(ParentInvitation).where(
            ParentInvitation.sender_id == sender_id, ParentInvitation.request_id == request_id
        )
    )


def result(invite, now):
    status = "expired" if invite.status == "pending" and invite.expires_at <= now else invite.status
    return ParentResult(invitation_id=invite.invitation_id, status=status)


@router.post("", operation_id="inviteParent")
def send(body: ParentRequest, current: Current, db: DB) -> ParentResult:
    actor = current[1]
    home, sender, recipient = adults(db, body.family_id, actor.account_id, body.recipient_id)
    require_new_home(db, sender, recipient)
    kid = lock_child(db, home, ref=body.child_ref)
    prior = prior_request(db, actor.account_id, body.request_id)
    now = db.scalar(select(func.clock_timestamp()))
    if prior:
        if prior.at_registration or (
            prior.family_id,
            prior.child_id,
            prior.recipient_id,
            prior.kind,
        ) != (home.family_id, kid, recipient.account_id, body.kind):
            raise HTTPException(409, "request_conflict")
        return result(prior, now)
    if home.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    if not check_relationship(db, home, kid, sender, recipient, body.kind):
        if body.kind == "parent":
            raise HTTPException(404, "family_unavailable")
        raise HTTPException(409, "invitation_unavailable")
    response = result(issue(db, home, kid, sender, recipient, body.request_id, body.kind), now)
    db.commit()
    return response


def invalidate(db, invite, status, code):
    invite.status = status
    db.commit()
    raise HTTPException(409, code)


def replayed(invite, decision, reviewer):
    if decision in ("mother", "father"):
        return invite.status == "accepted" and decision == invite.confirmed_role
    if decision == "withdraw":
        return invite.status == "withdrawn"
    if decision == "decline":
        return invite.status == "declined" and invite.recipient_agreed_at is None
    if decision == "accept_joint":
        return invite.status == "accepted" and invite.kind == "joint_basic"
    if not reviewer:
        return False
    if decision == "oppose":
        return invite.status == "declined" and reviewer.approved is False
    return invite.status == "accepted" and reviewer.approved is True


@router.post("/decisions", operation_id="decideParent")
def decide(body: ParentDecision, current: Current, db: DB) -> ParentResult:
    actor = current[1].account_id
    decision = body.decision
    review = decision in ("approve", "oppose")
    criteria = (
        ParentInvitation.sender_id == actor
        if decision == "withdraw"
        else ParentInvitation.recipient_id == actor
    )
    if review:
        criteria = ParentInvitation.invitation_id.in_(
            select(JointReviewer.invitation_id).where(JointReviewer.account_id == actor)
        )
    row = db.execute(
        select(
            ParentInvitation.family_id, ParentInvitation.sender_id, ParentInvitation.recipient_id
        ).where(ParentInvitation.invitation_id == body.invitation_id, criteria)
    ).one_or_none()
    if not row:
        raise HTTPException(404, "invitation_unavailable")
    home, sender, recipient = adults(db, *row)
    invite = db.get(ParentInvitation, body.invitation_id, with_for_update=True)
    if decision not in ("withdraw", "decline", "oppose"):
        require_new_home(db, sender, recipient)
    kid = lock_child(db, home, kid=invite.child_id)
    reviewers = {
        r.account_id: r
        for r in db.scalars(
            select(JointReviewer)
            .where(JointReviewer.invitation_id == body.invitation_id)
            .with_for_update()
        )
    }
    reviewer = reviewers.get(actor)
    now = db.scalar(select(func.clock_timestamp()))
    if invite.status != "pending":
        if replayed(invite, decision, reviewer):
            return result(invite, now)
        raise HTTPException(409, "invitation_unavailable")
    if invite.expires_at <= now:
        invalidate(db, invite, "expired", "invitation_expired")
    if decision == "withdraw":
        invite.status = "withdrawn"
    elif decision == "decline" and invite.recipient_agreed_at is None:
        invite.status = "declined"
    else:
        if not check_relationship(db, home, kid, sender, recipient, invite.kind):
            invalidate(db, invite, "stale", "invitation_unavailable")
        now = db.scalar(select(func.clock_timestamp()))
        if invite.expires_at <= now:
            invalidate(db, invite, "expired", "invitation_expired")
        if invite.kind == "parent":
            if decision not in ("mother", "father"):
                raise HTTPException(409, "invitation_unavailable")
            invite.confirmed_role = decision
            invite.recipient_agreed_at = now
            invite.status = "accepted"
            if not db.get(Membership, (home.family_id, recipient.person_id)):
                db.add(
                    Membership(
                        family_id=home.family_id,
                        person_id=recipient.person_id,
                        manages_roster=False,
                    )
                )
                db.flush()
            db.add(
                ParentLink(
                    family_id=home.family_id,
                    child_id=kid,
                    parent_id=recipient.person_id,
                    role=decision,
                )
            )
            db.execute(
                update(ElderInvitation)
                .where(
                    ElderInvitation.family_id == home.family_id,
                    ElderInvitation.recipient_id == recipient.account_id,
                    ElderInvitation.status == "pending",
                )
                .values(status="stale")
            )
            home.roster_version += 1
        else:
            confirm_joint(db, invite, reviewers, reviewer, decision)
    response = result(invite, now)
    db.commit()
    return response


def confirm_joint(db, invite, reviewers, reviewer, decision):
    versions = guardian_versions(db, invite.child_id)
    now = db.scalar(select(func.clock_timestamp()))
    if invite.expires_at <= now:
        invalidate(db, invite, "expired", "invitation_expired")
    primary = db.get(ChildManager, (invite.child_id, invite.sender_id), with_for_update=True)
    if not valid_manager(primary, now):
        invalidate(db, invite, "stale", "invitation_unavailable")
    if not versions or versions != {k: r.version for k, r in reviewers.items()}:
        invalidate(db, invite, "stale", "guardians_changed")
    if decision == "accept_joint":
        if not invite.recipient_agreed_at:
            invite.recipient_agreed_at = now
    elif decision in ("approve", "oppose") and reviewer:
        if reviewer.reviewed_at and reviewer.approved != (decision == "approve"):
            raise HTTPException(409, "invitation_unavailable")
        if not reviewer.reviewed_at:
            reviewer.approved = decision == "approve"
            reviewer.reviewed_at = now
        if decision == "oppose":
            invite.status = "declined"
            return
    else:
        raise HTTPException(409, "invitation_unavailable")
    if invite.recipient_agreed_at and all(r.approved for r in reviewers.values()):
        invite.status = "accepted"
        manager = db.get(ChildManager, (invite.child_id, invite.recipient_id), with_for_update=True)
        if manager is None:
            db.add(
                ChildManager(
                    child_id=invite.child_id,
                    account_id=invite.recipient_id,
                    role="joint",
                    starts_at=now,
                )
            )
        elif can_start_joint(manager, now):
            manager.starts_at = now
            manager.ends_at = None
            manager.authorization_ref = uuid4()
        else:
            raise HTTPException(409, "invitation_unavailable")
