"""仅显示本人参与的待办。提交仍走原申请的加锁核验流程。"""

from datetime import datetime
from itertools import groupby
from typing import Literal
from uuid import UUID

from fastapi import APIRouter
from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import ChildManager, GuardianVerification, JointReviewer, ParentInvitation
from .parents import valid_guardian, valid_manager

router = APIRouter(prefix="/v1", responses={401: {"model": Problem}})


class GuardianProgress(Model):
    nickname: str
    is_me: bool
    approved: bool


class GuardianReview(Model):
    invitation_id: UUID
    kind: Literal["joint_basic"]
    child_name: str
    sender_name: str
    recipient_name: str
    recipient_agreed: bool
    expires_at: datetime
    can_review: bool
    needs_recheck: bool
    reviewers: list[GuardianProgress]


class GuardianReviews(Model):
    items: list[GuardianReview]


def pending_reviews(actor: UUID):
    """在同一快照比对邀请名单、每人资格版本及新增的必要参与人。"""
    sender, recipient, child = aliased(Person), aliased(Person), aliased(Person)
    applicant, target = aliased(Account), aliased(Account)
    i, r, g = ParentInvitation, JointReviewer, GuardianVerification
    invited = select(r.invitation_id).where(r.account_id == actor)
    added = (
        select(g.account_id)
        .outerjoin(r, (r.invitation_id == i.invitation_id) & (r.account_id == g.account_id))
        .where(g.child_id == i.child_id, g.state != "revoked", r.account_id.is_(None))
        .correlate(i)
        .exists()
    )
    now = func.statement_timestamp()
    return (
        select(
            i,
            child.nickname.label("child"),
            sender.nickname.label("sender"),
            recipient.nickname.label("recipient"),
            ChildManager,
            r,
            g,
            Account.active,
            Person.nickname.label("reviewer"),
            added.label("added"),
            now.label("now"),
        )
        .select_from(i)
        .join(sender, sender.account_id == i.sender_id)
        .join(applicant, applicant.account_id == i.sender_id)
        .join(recipient, recipient.account_id == i.recipient_id)
        .join(target, target.account_id == i.recipient_id)
        .join(child, child.person_id == i.child_id)
        .join(
            ChildManager,
            (ChildManager.child_id == i.child_id) & (ChildManager.account_id == i.sender_id),
        )
        .join(r, r.invitation_id == i.invitation_id)
        .join(Account, Account.account_id == r.account_id)
        .join(Person, Person.account_id == r.account_id)
        .outerjoin(g, (g.child_id == i.child_id) & (g.account_id == r.account_id))
        .where(
            i.kind == "joint_basic",
            i.status == "pending",
            i.expires_at > now,
            applicant.active,
            target.active,
            (i.sender_id == actor) | (i.recipient_id == actor) | i.invitation_id.in_(invited),
        )
        .order_by(i.created_at.desc(), i.invitation_id, Person.nickname, r.account_id)
    )


def summarize(rows, actor: UUID):
    first = rows[0]
    invitation = first.ParentInvitation
    primary = first.ChildManager
    if primary.role != "primary" or not valid_manager(primary, first.now):
        return None
    current = {}
    changed = first.added
    for row in rows:
        proof = row.GuardianVerification
        vote = row.JointReviewer
        if not valid_guardian(proof, row.active, first.now):
            changed = True
            continue
        if proof.version != vote.version:
            changed = True
        current[vote.account_id] = GuardianProgress(
            nickname=row.reviewer, is_me=actor == vote.account_id, approved=vote.approved is True
        )

    if actor not in (invitation.sender_id, invitation.recipient_id) and actor not in current:
        return None
    # 仅仅受邀参与代管，并不授予读取监护人名单的权限。
    show_roster = not changed and (actor == invitation.sender_id or actor in current)
    return GuardianReview(
        invitation_id=invitation.invitation_id,
        kind=invitation.kind,
        child_name=first.child,
        sender_name=first.sender,
        recipient_name=first.recipient,
        expires_at=invitation.expires_at,
        recipient_agreed=invitation.recipient_agreed_at is not None,
        needs_recheck=changed,
        can_review=not changed and actor in current and not current[actor].approved,
        reviewers=list(current.values()) if show_roster else [],
    )


def visible_reviews(db, actor: UUID) -> list[GuardianReview]:
    rows = db.execute(pending_reviews(actor))
    items = []
    for _, group in groupby(rows, key=lambda row: row.ParentInvitation.invitation_id):
        review = summarize(list(group), actor)
        if review:
            items.append(review)
    return items


def reviewable_ids(db, actor: UUID) -> set[UUID]:
    return {r.invitation_id for r in visible_reviews(db, actor) if r.can_review}


@router.get("/guardian-reviews", operation_id="myGuardianReviews")
def reviews(current: Current, db: DB) -> GuardianReviews:
    return GuardianReviews(items=visible_reviews(db, current[1].account_id))
