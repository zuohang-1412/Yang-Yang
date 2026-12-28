import os
import unicodedata
from datetime import date, datetime, timedelta, timezone
from typing import Literal
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException
from pydantic import Field, field_validator
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .eligibility import require_new_home
from .models import ChildManager, ChildOrigin, ParentLink, RegistrationConsent
from .parents import adults, issue, prior_request

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


class RosterCheck(Model):
    family_id: UUID
    roster_version: int = Field(ge=1)


class RegistrationPermission(Model):
    consent_id: UUID
    expires_at: datetime


class ChildDetails(Model):
    request_id: UUID
    nickname: str = Field(max_length=24)
    parent_role: Literal["mother", "father"]

    @field_validator("nickname")
    @classmethod
    def clean(cls, value):
        if not value.strip() or any(unicodedata.category(c) in ("Cc", "Cs") for c in value):
            raise ValueError("请填写孩子小名")
        return value.strip()


class SoloChildRequest(ChildDetails):
    consent_id: UUID


class ConfirmedChild(ChildDetails):
    guardian_consent: bool = Field(strict=True)
    birthday: str = ""

    @field_validator("guardian_consent")
    @classmethod
    def require_consent(cls, value):
        if not value:
            raise ValueError("请先确认监护人同意")
        return value

    @field_validator("birthday")
    @classmethod
    def check_birthday(cls, value):
        if value:
            birth = date.fromisoformat(value)
            today = datetime.now(timezone(timedelta(hours=8))).date()
            if birth.isoformat() != value or birth > today or birth.year < 1900:
                raise ValueError("请检查出生日期")
        return value

    @property
    def birth(self):
        return date.fromisoformat(self.birthday) if self.birthday else None


class ConfirmedFamilyChild(ConfirmedChild, RosterCheck):
    recipient_id: str = Field(default="", pattern=r"^(?:YY[0-9]{10})?$")


def check_trial_enabled():
    # 试用环境的声明只对应本次建档，绝不签发监护资格或通用凭证。
    if (
        os.getenv("YY_ENV") not in ("development", "test")
        or os.getenv("YY_TEST_CHILD_CONSENT") != "1"
    ):
        raise HTTPException(403, "child_confirmation_unavailable")


def consent_fields(db, account_id):
    now = db.scalar(select(func.clock_timestamp()))
    return {
        "consent_id": uuid4(),
        "account_id": account_id,
        "granted_at": now,
        "expires_at": now + timedelta(minutes=30),
    }


class ChildRequest(SoloChildRequest, RosterCheck):
    pass


class WithParentRequest(ChildRequest):
    recipient_id: str = Field(pattern=r"^YY[0-9]{10}$")


class RegistrationResult(Model):
    request_id: UUID
    nickname: str


def locked_family(
    db: Session, actor: Account, person: Person, family_id: UUID, recipient: Person | None = None
) -> Family:
    # 先锁账号，确保同一请求号不能跨家庭重复使用。再锁家庭与申请人的成员权限。
    active = db.scalar(
        select(Account.active).where(Account.account_id == actor.account_id).with_for_update()
    )
    if not active:
        raise HTTPException(401, "sign_in_required")
    family = db.scalar(
        select(Family)
        .join(Membership)
        .where(
            Family.family_id == family_id,
            Membership.person_id == person.person_id,
            Membership.manages_roster,
        )
        .with_for_update()
    )
    if not family:
        raise HTTPException(404, "family_unavailable")
    if recipient is None:
        require_new_home(db, person)
    else:
        require_new_home(db, person, recipient)
    return family


def latest_version(family: Family, body: RosterCheck):
    if family.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")


def permission(db: Session, family: Family, actor: Account, consent_id: UUID | None = None):
    c = RegistrationConsent
    query = select(c).where(
        c.family_id == family.family_id,
        c.account_id == actor.account_id,
        c.used_at.is_(None),
        c.revoked_at.is_(None),
    )
    if consent_id is not None:
        query = query.where(c.consent_id == consent_id)
    else:
        query = query.where(
            c.expires_at > func.statement_timestamp(), c.granted_at <= func.statement_timestamp()
        )
    grant = db.scalar(query.order_by(c.granted_at.desc(), c.consent_id).limit(1).with_for_update())
    now = db.scalar(select(func.clock_timestamp()))
    if not grant or not grant.granted_at <= now < grant.expires_at:
        raise HTTPException(409, "registration_consent_required")
    return grant, now


@router.post("/child-registration-checks", operation_id="checkChildRegistration")
def check(body: RosterCheck, current: Current, db: DB) -> RegistrationPermission:
    _, actor, person = current
    family = locked_family(db, actor, person, body.family_id)
    latest_version(family, body)
    grant, _ = permission(db, family, actor)
    return RegistrationPermission(consent_id=grant.consent_id, expires_at=grant.expires_at)


@router.post("/child-registrations", operation_id="registerChild")
def register(body: ChildRequest, current: Current, db: DB) -> RegistrationResult:
    return create_child(db, current, body)


@router.post("/child-registrations/with-parent", operation_id="registerAndInviteParent")
def register_with_parent(body: WithParentRequest, current: Current, db: DB) -> RegistrationResult:
    return create_child(db, current, body, body.recipient_id)


@router.post("/child-registrations/confirm", operation_id="confirmFamilyChild")
def confirm_child(body: ConfirmedFamilyChild, current: Current, db: DB) -> RegistrationResult:
    check_trial_enabled()
    return create_child(db, current, body, body.recipient_id or None, birthday=body.birth)


def create_child(db, current, body, recipient_id=None, *, birthday=None):
    in_app = isinstance(body, ConfirmedFamilyChild)
    _, actor, parent = current
    recipient = None
    if recipient_id:
        prior = db.scalar(
            select(RegistrationConsent).where(
                RegistrationConsent.account_id == actor.account_id,
                RegistrationConsent.request_id == body.request_id,
            )
        )
        if prior:
            invitation = prior_request(db, actor.account_id, body.request_id)
            if (
                not invitation
                or not invitation.at_registration
                or db.get(Account, invitation.recipient_id).public_id != recipient_id
            ):
                raise HTTPException(409, "request_conflict")
        _, parent, recipient = adults(
            db, body.family_id, actor.account_id, recipient_id, partners_only=True
        )
    family = locked_family(db, actor, parent, body.family_id, recipient)
    prior = db.scalar(
        select(RegistrationConsent).where(
            RegistrationConsent.account_id == actor.account_id,
            RegistrationConsent.request_id == body.request_id,
        )
    )
    result = RegistrationResult(request_id=body.request_id, nickname=body.nickname)
    original = prior_request(db, actor.account_id, body.request_id)
    if original and (
        not prior
        or not recipient
        or not original.at_registration
        or original.recipient_id != recipient.account_id
    ):
        raise HTTPException(409, "request_conflict")
    if prior:
        if recipient and not original:
            raise HTTPException(409, "request_conflict")
        if prior.family_id != family.family_id or (
            not in_app and prior.consent_id != body.consent_id
        ):
            raise HTTPException(409, "request_conflict")
        link = db.get(ParentLink, (family.family_id, prior.child_id, parent.person_id))
        if (
            not link
            or link.role != body.parent_role
            or db.get(Person, prior.child_id).nickname != body.nickname
            or db.get(ChildOrigin, prior.child_id).birth_date != birthday
        ):
            raise HTTPException(409, "request_conflict")
        return result

    latest_version(family, body)
    if in_app:
        # 先锁账号、名单和权限。确认记录的创建、核验、消费与孩子建档同成同败。
        grant = RegistrationConsent(
            family_id=family.family_id, **consent_fields(db, actor.account_id)
        )
        db.add(grant)
        db.flush()
        consent_id = grant.consent_id
    else:
        consent_id = body.consent_id
    grant, now = permission(db, family, actor, consent_id)
    kid = Person(nickname=body.nickname)
    db.add(kid)
    db.flush()
    db.add(Membership(family_id=family.family_id, person_id=kid.person_id))
    db.flush()
    db.add_all(
        [
            ChildOrigin(child_id=kid.person_id, created_by=actor.account_id, birth_date=birthday),
            ChildManager(child_id=kid.person_id, account_id=actor.account_id, role="primary"),
            ParentLink(
                family_id=family.family_id,
                child_id=kid.person_id,
                parent_id=parent.person_id,
                role=body.parent_role,
            ),
        ]
    )
    if recipient:
        issue(
            db, family, kid.person_id, parent, recipient, body.request_id, "parent", combined=True
        )
    grant.request_id = body.request_id
    grant.child_id = kid.person_id
    grant.used_at = now
    family.roster_version += 1
    db.commit()
    return result
