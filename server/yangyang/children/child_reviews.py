"""对尚未生效的共同代管提出复核。案件详情只向仍有资格的申请人返回。"""

from datetime import datetime
from itertools import groupby
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import func, select, tuple_
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import aliased

from yangyang.family.models import Family
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .api import verified_guardians
from .models import ChildReviewCase as Case
from .models import ChildReviewEvent as Event
from .models import GuardianVerification, ParentInvitation
from .parents import valid_guardian

router = APIRouter(
    prefix="/v1/child-reviews", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)
Reason = Literal["unreachable", "qualification", "declined"]
Stage = Literal["submitted", "needs_info", "supplemented", "returned", "appealed", "closed"]


class ReviewProposal(Model):
    invitation_id: UUID
    child_name: str
    manager_name: str
    created_at: datetime
    status: Literal["pending", "declined", "stale", "expired", "paused"]


class ReviewMoment(Model):
    status: Stage
    recorded_at: datetime


class ReviewProgress(Model):
    case_id: UUID
    child_name: str
    manager_name: str
    reason: Reason
    status: Stage
    version: int
    history: list[ReviewMoment]


class ChildReviews(Model):
    proposals: list[ReviewProposal]
    cases: list[ReviewProgress]


class ReviewRequest(Model):
    request_id: UUID
    invitation_id: UUID
    reason: Reason


class ReviewAction(Model):
    request_id: UUID
    case_id: UUID
    version: int = Field(ge=1)
    action: Literal["supplement", "appeal"]


def latest_proposal():
    i, newer = ParentInvitation, aliased(ParentInvitation)
    return (
        ~select(newer.invitation_id)
        .where(
            newer.kind == "joint_basic",
            newer.child_id == i.child_id,
            newer.recipient_id == i.recipient_id,
            tuple_(newer.created_at, newer.invitation_id) > tuple_(i.created_at, i.invitation_id),
        )
        .correlate(i)
        .exists()
    )


def visible_to(actor, child):
    verified = verified_guardians().subquery()
    subjects = select(verified.c.child_id).where(verified.c.account_id == actor)
    return (child.account_id == actor) | child.person_id.in_(subjects)


def progress(case, child_name, manager_name, events):
    history = [ReviewMoment(status=e.status, recorded_at=e.recorded_at) for e in events]
    return ReviewProgress(
        case_id=case.case_id,
        child_name=child_name,
        manager_name=manager_name,
        reason=case.reason,
        status=history[-1].status,
        version=events[-1].version,
        history=history,
    )


def case_rows(actor):
    i = ParentInvitation
    child, manager = aliased(Person), aliased(Person)
    return (
        select(Case, child.nickname, manager.nickname, Event)
        .select_from(Case)
        .join(i, i.invitation_id == Case.invitation_id)
        .join(child, child.person_id == i.child_id)
        .join(manager, manager.account_id == i.recipient_id)
        .join(Event, Event.case_id == Case.case_id)
        .where(Case.requester_id == actor, visible_to(actor, child))
        .order_by(i.created_at.desc(), Case.case_id, Event.version)
    )


def cases(db, actor, case_id=None):
    query = case_rows(actor)
    if case_id is not None:
        query = query.where(Case.case_id == case_id)
    for _, group in groupby(db.execute(query), key=lambda row: row[0].case_id):
        rows = list(group)
        case, kid, target, _ = rows[0]
        yield progress(case, kid, target, [row[3] for row in rows])


def proposal_status(invite, now):
    if invite.status == "pending" and invite.expires_at <= now:
        return "expired"
    return invite.status


@router.get("", operation_id="myChildReviews")
def reviews(current: Current, db: DB) -> ChildReviews:
    actor = current[1].account_id
    i = ParentInvitation
    child, manager = aliased(Person), aliased(Person)
    rows = db.execute(
        select(i, child.nickname, manager.nickname, Case.requester_id, func.statement_timestamp())
        .select_from(i)
        .join(child, child.person_id == i.child_id)
        .join(manager, manager.account_id == i.recipient_id)
        .join(Account, Account.account_id == i.recipient_id)
        .outerjoin(Case, Case.invitation_id == i.invitation_id)
        .where(
            Account.active,
            visible_to(actor, child),
            i.kind == "joint_basic",
            i.status.in_(("pending", "declined", "stale", "expired")),
            latest_proposal(),
            Case.closed_at.is_(None),
            Case.requester_id.is_(None) | (Case.requester_id != actor),
        )
        .order_by(i.created_at.desc(), i.invitation_id)
    )
    return ChildReviews(
        proposals=[
            ReviewProposal(
                invitation_id=i.invitation_id,
                child_name=kid,
                manager_name=who,
                created_at=i.created_at,
                status="paused" if requester else proposal_status(i, now),
            )
            for i, kid, who, requester, now in rows
        ],
        cases=list(cases(db, actor)),
    )


def unavailable():
    return HTTPException(404, "review_unavailable")


def changed():
    return HTTPException(409, "review_changed")


def require_eligible(db, actor, kid):
    subject = db.scalar(
        select(Person)
        .where(Person.person_id == kid)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    if subject.account_id == actor:
        return
    proof = db.get(GuardianVerification, (kid, actor), with_for_update=True)
    if not valid_guardian(proof, True, db.scalar(select(func.clock_timestamp()))):
        raise unavailable()


def receipt(db, actor, case_id):
    result = next(cases(db, actor, case_id), None)
    if result is None:
        raise unavailable()
    db.commit()
    return result


@router.post("", operation_id="requestChildReview")
def request_review(body: ReviewRequest, current: Current, db: DB) -> ReviewProgress:
    actor = current[1].account_id
    i = ParentInvitation
    # 先筛选可见范围，再沿用答复时的双方账号、家庭和邀请锁顺序。
    child = aliased(Person)
    row = db.execute(
        select(i.sender_id, i.recipient_id, i.family_id)
        .join(child, child.person_id == i.child_id)
        .where(
            i.invitation_id == body.invitation_id, i.kind == "joint_basic", visible_to(actor, child)
        )
    ).one_or_none()
    if not row:
        raise unavailable()
    active = set(
        db.scalars(
            select(Account.account_id)
            .where(Account.account_id.in_([row.sender_id, row.recipient_id]), Account.active)
            .order_by(Account.account_id)
            .with_for_update()
        )
    )
    if row.recipient_id not in active:
        raise unavailable()
    db.get(Family, row.family_id, with_for_update=True)
    invite = db.get(i, body.invitation_id, with_for_update=True)
    require_eligible(db, actor, invite.child_id)
    existing = db.scalar(select(Case).where(Case.invitation_id == invite.invitation_id))
    if existing:
        if (existing.requester_id, existing.request_id, existing.reason) != (
            actor,
            body.request_id,
            body.reason,
        ):
            raise changed()
        return receipt(db, actor, existing.case_id)
    status = proposal_status(invite, db.scalar(select(func.clock_timestamp())))
    reasons = {
        "pending": ("unreachable", "qualification"),
        "declined": ("declined",),
        "stale": ("qualification",),
        "expired": ("unreachable",),
    }
    if body.reason not in reasons.get(status, ()) or not db.scalar(
        select(i.invitation_id).where(i.invitation_id == invite.invitation_id, latest_proposal())
    ):
        raise changed()
    case_id = db.scalar(
        insert(Case)
        .values(
            invitation_id=invite.invitation_id,
            requester_id=actor,
            reason=body.reason,
            request_id=body.request_id,
        )
        .on_conflict_do_nothing()
        .returning(Case.case_id)
    )
    if case_id is None:
        raise changed()
    if invite.status == "pending":
        invite.status = "expired" if status == "expired" else "stale"
    db.add(Event(case_id=case_id, status="submitted", version=1, request_id=body.request_id))
    return receipt(db, actor, case_id)


@router.post("/actions", operation_id="respondChildReview")
def respond(body: ReviewAction, current: Current, db: DB) -> ReviewProgress:
    actor = current[1].account_id
    case = db.scalar(
        select(Case)
        .where(Case.case_id == body.case_id, Case.requester_id == actor)
        .with_for_update()
    )
    if not case:
        raise unavailable()
    require_eligible(db, actor, db.get(ParentInvitation, case.invitation_id).child_id)
    prior = db.scalar(
        select(Event).where(Event.case_id == body.case_id, Event.request_id == body.request_id)
    )
    expected, next_stage = {
        "supplement": ("needs_info", "supplemented"),
        "appeal": ("returned", "appealed"),
    }[body.action]
    if prior:
        if prior.version != body.version + 1 or prior.status != next_stage:
            raise changed()
    else:
        last = db.scalar(
            select(Event)
            .where(Event.case_id == case.case_id)
            .order_by(Event.version.desc())
            .limit(1)
        )
        if last.version != body.version or last.status != expected:
            raise changed()
        db.add(
            Event(
                case_id=case.case_id,
                version=last.version + 1,
                status=next_stage,
                request_id=body.request_id,
            )
        )
    return receipt(db, actor, case.case_id)
