from datetime import UTC, datetime, timedelta

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select

from yangyang.children.models import ChildManager, ChildOrigin, ParentLink
from yangyang.family.elder_models import ElderInvitation, ElderLink, invitation_tail
from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current, digest
from yangyang.identity.models import Person
from yangyang.identity.schema import Problem

from .models import CareGrant, CareSample
from .schema import (
    CareDecision,
    CareInvitation,
    CareInvitations,
    CareOption,
    CareOptions,
    CareRecipient,
    CareRequest,
    CareRevocation,
    CareScope,
    CareView,
    ManagedChild,
    ManagedChildren,
    SampleReceipt,
    SampleRequest,
)
from .scope import current_grant, eligible, lock_scope

router = APIRouter(
    prefix="/v1", responses={s: {"model": Problem} for s in (401, 403, 404, 409, 422)}
)


@router.get("/care-options", operation_id="careOptions")
def care_options(current: Current, db: DB) -> CareOptions:
    children = {}
    positions = child_positions(current)
    options = (
        eligible(current[1].account_id)
        .join(
            positions,
            (positions.c.family_id == ElderLink.family_id)
            & (positions.c.person_id == ElderLink.child_id),
        )
        .add_columns(positions.c.child_number)
        .order_by(None)
        .order_by(
            Family.created_at,
            Family.family_id,
            positions.c.child_number,
            ElderLink.confirmed_at,
            ElderLink.elder_id,
        )
    )
    for source in db.execute(options):
        option = children.setdefault(
            source.child_ref,
            CareOption(
                family_id=source.family_id,
                family_name=source.family_name,
                roster_version=source.roster_version,
                child_ref=source.child_ref,
                child_number=source.child_number,
                child_name=source.child_name,
                recipients=[],
            ),
        )
        option.recipients.append(
            CareRecipient(
                member_ref=source.recipient_ref,
                invitation_tail=invitation_tail(source.invitation_id),
                nickname=source.recipient_name,
                role=source.role,
                yangyang_id=source.yangyang_id,
            )
        )
    return CareOptions(items=list(children.values()))


def present(grant, source, actor, now):
    status = grant.status
    if status in ("pending", "accepted") and grant.ends_at <= now:
        status = "expired"
    return CareInvitation(
        grant_id=grant.grant_id,
        invitation_tail=invitation_tail(source.invitation_id),
        direction="sent" if grant.sender_id == actor else "received",
        family_name=source.family_name,
        child_name=source.child_name,
        sender_name=source.sender_name,
        recipient_name=source.recipient_name,
        role=source.role,
        category=grant.category,
        access=grant.access,
        starts_at=grant.starts_at,
        ends_at=grant.ends_at,
        status=status,
        revoked_at=grant.revoked_at.isoformat() if grant.revoked_at else "",
    )


@router.get("/care-grants", operation_id="careGrants")
def care_grants(current: Current, db: DB) -> CareInvitations:
    actor = current[1].account_id
    grants = db.scalars(
        select(CareGrant)
        .where((CareGrant.sender_id == actor) | (CareGrant.recipient_id == actor))
        .order_by(CareGrant.created_at.desc(), CareGrant.grant_id)
    ).all()
    # 已失去关系或管理权限的记录不再返回家庭资料。
    sources = {}
    for sender in {g.sender_id for g in grants}:
        statement = eligible(sender)
        if sender != actor:
            statement = statement.where(ElderInvitation.recipient_id == actor)
        for source in db.execute(statement):
            sources[(sender, source.invitation_id)] = source
    now = db.scalar(select(func.clock_timestamp()))
    return CareInvitations(
        items=[
            present(g, source, actor, now)
            for g in grants
            if (source := sources.get((g.sender_id, g.link_invitation_id))) is not None
            and (source.family_id, source.child_id, source.recipient_id)
            == (g.family_id, g.child_id, g.recipient_id)
        ]
    )


@router.post("/care-grants", operation_id="inviteCare")
def invite_care(body: CareRequest, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    recipient = db.scalar(
        select(Person.account_id)
        .join(Membership)
        .where(Membership.family_id == body.family_id, Membership.member_ref == body.recipient_ref)
    )
    if not recipient or recipient == actor:
        raise HTTPException(404, "care_unavailable")
    statement = lock_scope(db, actor, recipient, body.family_id)
    source = next(
        (
            row
            for row in db.execute(statement)
            if row.child_ref == body.child_ref and row.recipient_ref == body.recipient_ref
        ),
        None,
    )
    if source is None:
        raise HTTPException(404, "care_unavailable")
    now = db.scalar(select(func.clock_timestamp()))
    fields = {
        "sender_id": actor,
        "recipient_id": recipient,
        "family_id": body.family_id,
        "child_id": source.child_id,
        "elder_id": source.elder_id,
        "link_invitation_id": source.invitation_id,
        "category": body.category,
        "access": body.access,
        "starts_at": body.starts_at,
        "ends_at": body.ends_at,
        "request_id": body.request_id,
    }
    existing = db.scalar(
        select(CareGrant).where(
            CareGrant.sender_id == actor, CareGrant.request_id == body.request_id
        )
    )
    if existing:
        if any(getattr(existing, k) != v for k, v in fields.items()):
            raise HTTPException(409, "request_mismatch")
        return present(existing, source, actor, now)
    if source.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    if body.ends_at <= now:
        raise HTTPException(409, "care_expired")
    overlapping = db.scalar(
        select(CareGrant).where(
            CareGrant.link_invitation_id == source.invitation_id,
            CareGrant.sender_id == actor,
            CareGrant.category == body.category,
            CareGrant.status.in_(("pending", "accepted")),
            CareGrant.ends_at > now,
            CareGrant.starts_at < body.ends_at,
            CareGrant.ends_at > body.starts_at,
        )
    )
    if overlapping:
        raise HTTPException(409, "care_overlap")
    grant = CareGrant(**fields)
    db.add(grant)
    db.flush()
    result = present(grant, source, actor, now)
    db.commit()
    return result


@router.post("/care-grants/decisions", operation_id="decideCare")
def decide_care(body: CareDecision, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    grant, source, now = current_grant(db, body.grant_id, actor, side="recipient")
    target = "accepted" if body.decision == "accept" else "declined"
    if grant.status not in ("pending", target):
        raise HTTPException(409, "care_unavailable")
    grant.status = target
    result = present(grant, source, actor, now)
    db.commit()
    return result


@router.post("/care-grants/revocations", operation_id="revokeCare")
def revoke_care(body: CareRevocation, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    grant, source, now = current_grant(db, body.grant_id, actor, side="sender")
    if grant.status == "revoked":
        return present(grant, source, actor, now)
    if grant.status not in ("pending", "accepted"):
        raise HTTPException(409, "care_unavailable")
    grant.status = "revoked"
    grant.revoked_at = now
    result = present(grant, source, actor, now)
    db.commit()
    return result


def use_scope(db, body, actor, *, write):
    grant, source, now = current_grant(
        db, body.grant_id, actor, side="recipient" if write else "either"
    )
    if grant.category != body.category:
        raise HTTPException(404, "care_unavailable")
    if grant.status != "accepted" or now < grant.starts_at:
        raise HTTPException(409, "care_inactive")
    if write and grant.access != "record":
        raise HTTPException(403, "care_read_only")
    return grant, source, now


def receipt(grant, source, sample):
    return SampleReceipt(
        child_name=source.child_name,
        author_name=source.recipient_name,
        category=grant.category,
        recorded_at=sample.recorded_at,
        occurred_ms=round((sample.occurred_at or sample.recorded_at).timestamp() * 1000),
    )


@router.post("/care-views", operation_id="viewCare")
def view_care(body: CareScope, current: Current, db: DB) -> CareView:
    grant, source, _ = use_scope(db, body, current[1].account_id, write=False)
    samples = db.scalars(
        select(CareSample)
        .where(CareSample.grant_id == grant.grant_id, CareSample.author_id == grant.recipient_id)
        .order_by(
            func.coalesce(CareSample.occurred_at, CareSample.recorded_at).desc(),
            CareSample.sample_id,
        )
    )
    return CareView(category=grant.category, samples=[receipt(grant, source, s) for s in samples])


@router.post("/care-samples", operation_id="recordSample")
def record_sample(body: SampleRequest, current: Current, db: DB) -> SampleReceipt:
    actor = current[1].account_id
    grant, source, now = use_scope(db, body, actor, write=True)
    sample = db.scalar(
        select(CareSample).where(
            CareSample.author_id == actor, CareSample.request_id == body.request_id
        )
    )
    event = (
        datetime(1970, 1, 1, tzinfo=UTC) + timedelta(milliseconds=body.occurred_ms)
        if body.occurred_ms
        else None
    )
    if event and not (grant.starts_at <= event < grant.ends_at and event <= now):
        raise HTTPException(409, "care_inactive")
    if sample and (sample.grant_id != grant.grant_id or sample.occurred_at != event):
        raise HTTPException(409, "request_mismatch")
    if not sample:
        sample = CareSample(
            grant_id=grant.grant_id,
            author_id=actor,
            request_id=body.request_id,
            recorded_at=now,
            occurred_at=event,
        )
        db.add(sample)
    result = receipt(grant, source, sample)
    db.commit()
    return result


def child_positions(current: Current):
    # 先按小家内的建档顺序编号，再筛选有已确认长辈的孩子，避免第二份档案被误标为第一份。
    homes = select(Membership.family_id).where(Membership.person_id == current[2].person_id)
    return (
        select(
            Membership.family_id,
            Membership.person_id,
            func.row_number()
            .over(
                partition_by=Membership.family_id,
                order_by=(ChildOrigin.created_at, Membership.person_id),
            )
            .label("child_number"),
        )
        .join(ChildOrigin, ChildOrigin.child_id == Membership.person_id)
        .where(Membership.family_id.in_(homes))
        .subquery()
    )


@router.get("/managed-children", operation_id="managedChildren")
def managed_children(request: Request, current: Current, db: DB) -> ManagedChildren:
    positions = child_positions(current)
    now = func.statement_timestamp()
    rows = (
        select(
            Person.person_id,
            Family.family_id,
            Family.name.label("family_name"),
            Family.roster_version,
            Membership.member_ref.label("child_ref"),
            Person.nickname.label("child_name"),
            positions.c.child_number,
            ChildManager.authorization_ref,
        )
        .select_from(positions)
        .join(Family, Family.family_id == positions.c.family_id)
        .join(Person, Person.person_id == positions.c.person_id)
        .join(
            Membership,
            (Membership.family_id == Family.family_id) & (Membership.person_id == Person.person_id),
        )
        .join(
            ParentLink,
            (ParentLink.family_id == Family.family_id) & (ParentLink.child_id == Person.person_id),
        )
        .join(ChildManager, ChildManager.child_id == Person.person_id)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .where(
            ParentLink.parent_id == current[2].person_id,
            ChildManager.account_id == current[1].account_id,
            ChildManager.suspended_at.is_(None),
            ChildManager.starts_at <= now,
            ChildManager.ends_at.is_(None) | (ChildManager.ends_at > now),
            Person.account_id.is_(None),
            ChildOrigin.birth_date.is_(None) | (ChildOrigin.birth_date <= func.current_date()),
        )
        .order_by(Family.family_id, positions.c.child_number)
    )
    items = []
    for row in db.execute(rows).mappings():
        fields = dict(row)
        person = fields.pop("person_id")
        # Stable within this account and family, independent of roster order and grants.
        story_ref = digest(
            request, "birth-story", f"{current[1].account_id}:{row.family_id}:{person}"
        ).hex()
        items.append(ManagedChild(story_ref=story_ref, **fields))
    return ManagedChildren(items=items)
