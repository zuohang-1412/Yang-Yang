"""个人空间首次建家。创建家庭与首个孩子共用一个事务。"""

from typing import Literal

from fastapi import APIRouter, HTTPException
from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current, profile
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem, Profile

from .eligibility import require_new_home
from .guardian_reviews import reviewable_ids
from .models import ParentInvitation, RegistrationConsent, SoloStart
from .parents import ParentCandidate, ParentNotice, adults, check_relationship, lock_child
from .registration import (
    ChildRequest,
    ConfirmedChild,
    RegistrationPermission,
    RegistrationResult,
    SoloChildRequest,
    check_trial_enabled,
    consent_fields,
    create_child,
    latest_version,
)

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


def has_home(db, person):
    return bool(
        db.scalar(
            select(Membership.family_id).where(
                Membership.person_id == person.person_id, Membership.manages_roster
            )
        )
    )


def solo_consent(db, current, consent_id=None):
    _, actor, person = current
    # 两份同意同时提交也只能建一次。等锁后重新读名单和数据库时间。
    if not db.scalar(
        select(Account.active).where(Account.account_id == actor.account_id).with_for_update()
    ):
        raise HTTPException(401, "sign_in_required")
    require_new_home(db, person)
    s = SoloStart
    query = select(s).where(s.account_id == actor.account_id)
    if consent_id is None:
        query = query.where(
            s.family_id.is_(None),
            s.revoked_at.is_(None),
            s.granted_at <= func.statement_timestamp(),
            s.expires_at > func.statement_timestamp(),
        )
    else:
        query = query.where(s.consent_id == consent_id)
    grant = db.scalar(query.order_by(s.granted_at.desc(), s.consent_id).limit(1).with_for_update())
    if grant and grant.family_id:
        return grant
    if has_home(db, person):
        raise HTTPException(409, "existing_home")
    now = db.scalar(select(func.clock_timestamp()))
    if not grant or grant.revoked_at or not grant.granted_at <= now < grant.expires_at:
        raise HTTPException(409, "registration_consent_required")
    return grant


@router.get("/solo-child-checks", operation_id="checkSoloChild")
def check(current: Current, db: DB) -> RegistrationPermission:
    grant = solo_consent(db, current)
    return RegistrationPermission(consent_id=grant.consent_id, expires_at=grant.expires_at)


@router.post("/solo-children", operation_id="registerSoloChild")
def register(body: SoloChildRequest, current: Current, db: DB) -> RegistrationResult:
    return _register(db, current, body)


@router.post("/solo-children/confirm", operation_id="confirmSoloChild")
def confirm_solo(body: ConfirmedChild, current: Current, db: DB) -> RegistrationResult:
    check_trial_enabled()
    actor = current[1].account_id
    if not db.scalar(select(Account.active).where(Account.account_id == actor).with_for_update()):
        raise HTTPException(401, "sign_in_required")
    previous = db.scalar(
        select(RegistrationConsent.consent_id)
        .join(SoloStart, SoloStart.consent_id == RegistrationConsent.consent_id)
        .where(
            RegistrationConsent.account_id == actor,
            RegistrationConsent.request_id == body.request_id,
        )
    )
    if previous is None:
        if has_home(db, current[2]):
            raise HTTPException(409, "existing_home")
        grant = SoloStart(**consent_fields(db, actor))
        db.add(grant)
        db.flush()
        previous = grant.consent_id
    request = SoloChildRequest(
        consent_id=previous,
        request_id=body.request_id,
        nickname=body.nickname,
        parent_role=body.parent_role,
    )
    return _register(db, current, request, birthday=body.birth)


def _register(db, current, body, *, birthday=None):
    grant = solo_consent(db, current, body.consent_id)
    if not grant.family_id:
        home = Family()
        db.add(home)
        db.flush()
        grant.family_id = home.family_id
        db.add_all(
            [
                Membership(
                    family_id=home.family_id, person_id=current[2].person_id, manages_roster=True
                ),
                RegistrationConsent(
                    consent_id=grant.consent_id,
                    account_id=grant.account_id,
                    family_id=home.family_id,
                    granted_at=grant.granted_at,
                    expires_at=grant.expires_at,
                ),
            ]
        )
        db.flush()
    # 只有原始请求可重试。复用建档提交时的权限校验、一次性消费与内容比对。
    return create_child(
        db,
        current,
        ChildRequest(**body.model_dump(), family_id=grant.family_id, roster_version=1),
        birthday=birthday,
    )


@router.post("/solo-parent-candidates", operation_id="lookupSoloParent")
def lookup(body: ParentCandidate, current: Current, db: DB) -> Profile:
    home, sender, other = adults(db, body.family_id, current[1].account_id, body.recipient_id)
    kid = lock_child(db, home, ref=body.child_ref)
    latest_version(home, body)
    if not check_relationship(db, home, kid, sender, other, "parent"):
        raise HTTPException(404, "family_unavailable")
    return profile(db.get(Account, other.account_id), other)


class SoloParentItem(Model):
    sender: Profile
    family_name: str
    child_name: str
    status: Literal["pending", "accepted"]
    confirmed_role: str
    notice: ParentNotice


class SoloParentInbox(Model):
    has_home: bool
    items: list[SoloParentItem]


@router.get("/solo-parent-inbox", operation_id="soloParentInbox")
def inbox(current: Current, db: DB) -> SoloParentInbox:
    # 接收者只读与自己有关的申请，不随邀请下发其他孩子、家庭标识或全家名单。
    _, actor, viewer = current
    kid = aliased(Person)
    i = ParentInvitation
    query = (
        select(i, Account, Person, kid.nickname, Family.name)
        .select_from(i)
        .join(
            SoloStart, (SoloStart.family_id == i.family_id) & (SoloStart.account_id == i.sender_id)
        )
        .join(Family, Family.family_id == i.family_id)
        .join(kid, kid.person_id == i.child_id)
        .join(Account, Account.account_id == i.sender_id)
        .join(Person, Person.account_id == i.sender_id)
        .where(
            i.recipient_id == actor.account_id,
            Account.active,
            ((i.status == "accepted") & (i.kind == "parent"))
            | ((i.status == "pending") & (i.expires_at > func.statement_timestamp())),
        )
        .order_by(i.created_at.desc())
    )
    rows = db.execute(query).all()
    reviewable = (
        reviewable_ids(db, actor.account_id)
        if any(row[0].kind == "joint_basic" for row in rows)
        else set()
    )
    items = [
        SoloParentItem(
            sender=profile(a, p),
            family_name=name,
            child_name=child,
            status=entry.status,
            confirmed_role=entry.confirmed_role or "",
            notice=ParentNotice(
                invitation_id=entry.invitation_id,
                kind=entry.kind,
                direction="received",
                expires_at=entry.expires_at,
                recipient_agreed=entry.recipient_agreed_at is not None,
                can_review=entry.invitation_id in reviewable,
            ),
        )
        for entry, a, p, child, name in rows
    ]
    return SoloParentInbox(has_home=has_home(db, viewer), items=items)
