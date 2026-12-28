from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select

from yangyang.children.models import ChildManager, ChildOrigin, ParentLink
from yangyang.family.elder_models import ElderInvitation, ElderLink, invitation_tail
from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current, digest
from yangyang.identity.models import Account, DeviceSession, Person
from yangyang.identity.schema import Problem

from .models import (
    BowelRecord,
    CareGrant,
    CareSample,
    Feeding,
    MedicationShare,
    MilkEvent,
    SleepNote,
    SleepStart,
)
from .schema import (
    BowelEntry,
    BowelHistory,
    BowelRequest,
    CareCode,
    CareDecision,
    CareHousehold,
    CareInvitation,
    CareInvitations,
    CareOption,
    CareOptions,
    CareRecipient,
    CareRequest,
    CareRevocation,
    CareScope,
    CareView,
    ChecklistItem,
    ChecklistResult,
    ChecklistSend,
    FeedEntry,
    FeedHistory,
    FeedRequest,
    FeedScope,
    FinishedSleep,
    ManagedChild,
    ManagedChildren,
    MedicationFact,
    MedicationHistory,
    MedicationKey,
    MedicationUpload,
    MilkEntry,
    MilkHistory,
    MilkRequest,
    NightNote,
    NightRequest,
    SampleReceipt,
    SampleRequest,
    SleepEntry,
    SleepRequest,
    SleepState,
    TemporaryRequest,
    TemporaryResult,
    WakeRequest,
)
from .scope import current_grant, eligible, lock_scope, temporary_scope, temporary_source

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
    if status in ("pending", "accepted") and (
        grant.ends_at <= now
        or (grant.code_hash and grant.created_at + timedelta(minutes=10) <= now)
    ):
        status = "expired"
    return CareInvitation(
        relation_id="" if grant.manager_ref else str(source.invitation_id),
        grant_id=grant.grant_id,
        invitation_tail=invitation_tail(
            grant.grant_id if grant.manager_ref else source.invitation_id
        ),
        direction="sent" if grant.sender_id == actor else "received",
        family_name=source.family_name,
        child_name=source.child_name,
        sender_name=source.sender_name,
        recipient_name=source.recipient_name,
        role="temporary" if grant.manager_ref else source.role,
        category=grant.category,
        access=grant.access,
        history_ms=round(grant.history_from.timestamp() * 1000) if grant.history_from else 0,
        starts_at=grant.starts_at.astimezone(UTC),
        ends_at=grant.ends_at.astimezone(UTC),
        status=status,
        claim_until=min(grant.ends_at, grant.created_at + timedelta(minutes=10)).isoformat()
        if grant.code_hash and status == "pending"
        else "",
        taken_at=grant.taken_at.isoformat() if grant.taken_at else "",
        revoked_at=grant.revoked_at.isoformat() if grant.revoked_at else "",
    )


@router.get("/care-grants", operation_id="careGrants")
def care_grants(current: Current, db: DB) -> CareInvitations:
    return list_grants(current, db)


@router.post("/care-grants/household", operation_id="householdCare")
def household_care(body: CareHousehold, current: Current, db: DB) -> CareInvitations:
    if not db.scalar(
        select(Membership.member_ref).where(
            Membership.family_id == body.family_id, Membership.person_id == current[2].person_id
        )
    ):
        return CareInvitations(items=[])
    return list_grants(current, db, body.family_id)


def list_grants(current, db, family=None):
    actor = current[1].account_id
    grants = db.scalars(
        select(CareGrant)
        .where((CareGrant.sender_id == actor) | (CareGrant.recipient_id == actor))
        .where(CareGrant.family_id == family if family is not None else True)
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
    temporary = []
    for grant in grants:
        if not grant.manager_ref:
            continue
        if grant.recipient_id == actor and (
            grant.code_hash or grant.status not in ("pending", "accepted") or grant.ends_at <= now
        ):
            continue
        if source := temporary_source(db, grant):
            temporary.append(present(grant, source, actor, now))
    return CareInvitations(
        items=temporary
        + [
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
    history = datetime.fromtimestamp(body.history_ms / 1000, UTC) if body.history_ms else None
    if history and not timedelta(0) <= body.starts_at - history <= timedelta(hours=25):
        raise HTTPException(422, "care_time")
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
        expected = history or (body.starts_at if existing.history_from is not None else None)
        if existing.history_from != expected or any(
            getattr(existing, k) != v for k, v in fields.items()
        ):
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
    grant = CareGrant(history_from=history or body.starts_at, **fields)
    db.add(grant)
    db.flush()
    result = present(grant, source, actor, now)
    db.commit()
    return result


@router.post("/care-grants/decisions", operation_id="decideCare")
def decide_care(body: CareDecision, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    grant, source, now = current_grant(db, body.grant_id, actor, side="recipient")
    verify_care_session(current, db)
    if grant.code_hash:
        raise HTTPException(409, "care_unavailable")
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


@router.post("/care-grants/take", operation_id="takeCare")
def take_care(body: CareRevocation, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    grant, source, now = current_grant(db, body.grant_id, actor, side="recipient")
    verify_care_session(current, db)
    if grant.status != "accepted" or now < grant.starts_at or grant.history_from is None:
        raise HTTPException(409, "care_inactive")
    if grant.taken_at is None:
        grant.taken_at = now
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
    # NULL identifies legacy invitations, which have no explicit handoff step.
    if write and grant.history_from is not None and grant.taken_at is None:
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


def managed_rows(current: Current):
    positions = child_positions(current)
    now = func.statement_timestamp()
    return (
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


@router.get("/managed-children", operation_id="managedChildren")
def managed_children(request: Request, current: Current, db: DB) -> ManagedChildren:
    rows = managed_rows(current)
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


def record_scope(body, request, current, db, write, category="food"):

    preview = body.target.startswith("preview:")
    if "/" not in body.target:
        try:
            grant_id = UUID(body.target.removeprefix("preview:"))
        except ValueError:
            raise HTTPException(404, "care_unavailable") from None
        actor = current[1].account_id
        if preview and not write:
            grant, _, now = current_grant(db, grant_id, actor, side="sender")
            if grant.status not in ("pending", "accepted") or category != grant.category:
                raise HTTPException(409, "care_inactive")
        elif not preview:
            grant, _, now = use_scope(
                db, CareScope(grant_id=grant_id, category=category), actor, write=write
            )
            if grant.recipient_id != actor:
                raise HTTPException(404, "care_unavailable")
        else:
            raise HTTPException(403, "care_read_only")
        verify_care_session(current, db)
        if write and body.occurred < grant.starts_at:
            raise HTTPException(409, "care_time")
        return grant.family_id, grant.child_id, grant.history_from or grant.starts_at, now
    try:
        family, child, auth = map(UUID, body.target.split("/"))
    except ValueError:
        raise HTTPException(404, "care_unavailable") from None
    db.get(Family, family, with_for_update=True)
    person = db.scalar(
        select(Membership.person_id).where(
            Membership.family_id == family, Membership.member_ref == child
        )
    )
    db.execute(
        select(ChildManager)
        .where(ChildManager.child_id == person, ChildManager.account_id == current[1].account_id)
        .with_for_update()
    )
    if not any(
        (c.family_id, c.child_ref, c.authorization_ref) == (family, child, auth)
        for c in managed_children(request, current, db).items
    ):
        raise HTTPException(404, "care_unavailable")
    return family, person, None, db.scalar(select(func.clock_timestamp()))


def feed_list(db, family, child, start):
    query = select(Feeding).where(Feeding.family_id == family, Feeding.child_id == child)
    if start:
        query = query.where(Feeding.occurred >= start, Feeding.recorded >= start)
    return list(db.scalars(query.order_by(Feeding.occurred.desc(), Feeding.recorded.desc())))


def feed_result(rows, conflict=""):
    visible = {str(row.id) for row in rows}
    items = [FeedEntry.model_validate(row, from_attributes=True) for row in rows]
    for item in items:
        if item.merged_into not in visible:
            item.merged_into = ""
    return FeedHistory(
        items=items,
        conflict=conflict,
    )


@router.post("/feed-history", operation_id="feedHistory")
def feed_history(body: FeedScope, request: Request, current: Current, db: DB) -> FeedHistory:
    family, child, start, _ = record_scope(body, request, current, db, False)
    return feed_result(feed_list(db, family, child, start))


@router.post("/feed-record", operation_id="feedRecord")
def feed_record(body: FeedRequest, request: Request, current: Current, db: DB) -> FeedHistory:
    actor = current[1].account_id
    family, child, start, now = record_scope(body, request, current, db, True)
    if body.occurred > now or (start and body.occurred < start):
        raise HTTPException(409, "care_time")
    values = body.model_dump(exclude={"candidate", "decision"})
    # 同一作者跨家庭复用请求号时，家庭锁之外还需串行检查。
    db.execute(
        select(func.pg_advisory_xact_lock(func.hashtextextended(f"{actor}:{body.request_id}", 0)))
    )
    family, child, start, now = record_scope(body, request, current, db, True)
    verify_care_session(current, db)
    previous = db.scalar(
        select(Feeding).where(Feeding.author_id == actor, Feeding.request_id == body.request_id)
    )
    rows = feed_list(db, family, child, start)
    if previous:
        if any(getattr(previous, k) != v for k, v in values.items()):
            raise HTTPException(409, "request_mismatch")
        return feed_result(rows)
    match = next(
        (
            str(r.id)
            for r in rows
            if not r.merged_into
            and r.unit == body.unit
            and r.amount == body.amount
            and abs(r.occurred - body.occurred) <= timedelta(minutes=5)
        ),
        "",
    )
    if match and (body.decision == "check" or body.candidate != match):
        return feed_result(rows, match)
    if not match and body.decision != "check":
        raise HTTPException(409, "candidate_changed")
    db.add(
        Feeding(
            **values,
            family_id=family,
            child_id=child,
            author_id=actor,
            author=current[2].nickname,
            recorded=now,
            merged_into=match if body.decision == "merge" else "",
        )
    )
    db.flush()
    result = feed_result(feed_list(db, family, child, start))
    db.commit()
    return result


def asleep_minutes(row):
    cursor = row.occurred
    elapsed = timedelta()
    for note in row.notes:
        if not note.disputed:
            elapsed += max(timedelta(), note.occurred - cursor)
            cursor = max(cursor, note.resumed)
    return (elapsed + (row.ended - cursor)) // timedelta(minutes=1)


def sleep_state(db, family, child, start, conflict=False, *, complete=False):
    query = select(SleepStart).filter_by(child_id=child, family_id=family)
    if start:
        query = query.where(SleepStart.occurred >= start, SleepStart.recorded >= start)
    items = []
    history = []
    rows = db.scalars(
        query.order_by(SleepStart.occurred.desc(), SleepStart.recorded.desc()).limit(
            None if complete else 31
        )
    ).all()
    by_sleep = {row.id: [] for row in rows}
    if rows:
        for note in db.scalars(
            select(SleepNote)
            .where(SleepNote.sleep_id.in_(list(by_sleep)))
            .order_by(SleepNote.occurred, SleepNote.recorded, SleepNote.request_id)
        ):
            by_sleep[note.sleep_id].append(note)
    for row in rows:
        notes = by_sleep[row.id]
        entry = SleepEntry(
            notes=[
                NightNote(
                    occurred=n.occurred.astimezone(UTC),
                    resumed=(n.resumed or n.occurred).astimezone(UTC),
                    disputed=n.resumed is None,
                    author=n.author,
                )
                for n in notes
            ],
            sleep_id=row.id,
            occurred=row.occurred.astimezone(UTC),
            author=row.author,
        )
        if row.ended is None:
            items.append(entry)
        else:
            history.append(
                FinishedSleep(
                    **entry.model_dump(), ended=row.ended.astimezone(UTC), end_author=row.end_author
                )
            )
    return SleepState(items=items, history=history if complete else history[:30], conflict=conflict)


@router.post("/sleep-current", operation_id="sleepCurrent")
def sleep_current(body: FeedScope, request: Request, current: Current, db: DB) -> SleepState:
    family, child, start, _ = record_scope(body, request, current, db, False, "sleep")
    return sleep_state(db, family, child, start)


@router.post("/sleep-trend", operation_id="sleepTrend")
def sleep_trend(body: FeedScope, request: Request, current: Current, db: DB) -> SleepState:
    if "/" not in body.target:
        raise HTTPException(404, "care_unavailable")
    family, child, start, _ = record_scope(body, request, current, db, False, "sleep")
    return sleep_state(db, family, child, start, complete=True)


def sleep_write(body, request, current, db, kind):
    actor = current[1].account_id
    _, child, _, _ = record_scope(body, request, current, db, True, "sleep")
    for key in (f"sleep:{child}", f"{kind}:{actor}:{body.request_id}"):
        db.execute(select(func.pg_advisory_xact_lock(func.hashtextextended(key, 0))))
    family, child, start, now = record_scope(body, request, current, db, True, "sleep")
    if body.occurred > now or (start and body.occurred < start):
        raise HTTPException(409, "care_time")
    verify_care_session(current, db)
    return actor, family, child, start, now


@router.post("/sleep-start", operation_id="sleepStart")
def sleep_start(body: SleepRequest, request: Request, current: Current, db: DB) -> SleepState:
    actor, family, child, start, now = sleep_write(body, request, current, db, "start")
    previous = db.scalar(select(SleepStart).filter_by(author_id=actor, request_id=body.request_id))
    if previous:
        if previous.target != body.target or previous.occurred != body.occurred:
            raise HTTPException(409, "request_mismatch")
        return sleep_state(db, family, child, start)
    row = db.scalar(select(SleepStart).filter_by(child_id=child, ended=None))
    if row:
        state = sleep_state(db, family, child, start, True)
        if not state.items:
            raise HTTPException(409, "care_unavailable")
        return state
    if db.scalar(
        select(SleepStart.id)
        .filter_by(child_id=child)
        .where(SleepStart.ended >= body.occurred)
        .limit(1)
    ):
        raise HTTPException(409, "care_time")
    row = SleepStart(
        **body.model_dump(),
        family_id=family,
        child_id=child,
        author_id=actor,
        author=current[2].nickname,
        recorded=now,
    )
    db.add(row)
    db.flush()
    result = sleep_state(db, family, child, start)
    db.commit()
    return result


@router.post("/sleep-end", operation_id="sleepEnd")
def sleep_end(body: WakeRequest, request: Request, current: Current, db: DB) -> SleepState:
    actor, family, child, start, now = sleep_write(body, request, current, db, "wake")
    previous = db.scalar(select(SleepStart).filter_by(end_actor=actor, end_request=body.request_id))
    if previous:
        if (previous.id, previous.end_target, previous.ended) != (
            body.sleep_id,
            body.target,
            body.occurred,
        ):
            raise HTTPException(409, "request_mismatch")
        return sleep_state(db, family, child, start)
    return finish_or_note(body, current, db, actor, family, child, start, now, None)


@router.post("/sleep-night", operation_id="sleepNight")
def sleep_night(body: NightRequest, request: Request, current: Current, db: DB) -> SleepState:
    scope = sleep_write(body, request, current, db, "wake")
    if db.scalar(select(SleepStart.id).filter_by(end_actor=scope[0], end_request=body.request_id)):
        raise HTTPException(409, "request_mismatch")
    return finish_or_note(body, current, db, *scope, body.resumed)


def finish_or_note(body, current, db, actor, family, child, start, now, resumed):
    note = db.get(SleepNote, (actor, body.request_id))
    if note:
        if (note.sleep_id, note.target, note.occurred, note.resumed) != (
            body.sleep_id,
            body.target,
            body.occurred,
            resumed,
        ):
            raise HTTPException(409, "request_mismatch")
        return sleep_state(db, family, child, start, resumed is None)
    row = db.scalar(
        select(SleepStart).filter_by(id=body.sleep_id, child_id=child, family_id=family)
    )
    if not row or (start and min(row.occurred, row.recorded) < start):
        raise HTTPException(409, "care_unavailable")
    if body.occurred < row.occurred or (
        resumed and not body.occurred < resumed <= (row.ended or now)
    ):
        raise HTTPException(409, "care_time")
    if resumed or row.ended:
        db.add(
            SleepNote(
                actor=actor,
                request_id=body.request_id,
                sleep_id=row.id,
                author=current[2].nickname,
                target=body.target,
                occurred=body.occurred,
                resumed=resumed,
                recorded=now,
            )
        )
        db.flush()
        result = sleep_state(db, family, child, start, resumed is None)
        db.commit()
        return result
    if db.scalar(
        select(SleepNote.actor).filter_by(sleep_id=row.id).where(SleepNote.resumed > body.occurred)
    ):
        raise HTTPException(409, "care_time")
    row.ended = body.occurred.astimezone(UTC)
    row.end_recorded = now
    row.end_target = body.target
    row.end_actor = actor
    row.end_request = body.request_id
    row.end_author = current[2].nickname
    db.flush()
    result = sleep_state(db, family, child, start)
    db.commit()
    return result


def bowel_scope(body, request, current, db):
    if body.target == "self":
        family, child = None, current[2].person_id
    elif "/" in body.target:
        family, child, _, _ = record_scope(body, request, current, db, True)
    else:
        # Invitations never confer access to bowel records.
        raise HTTPException(404, "care_unavailable")
    verify_care_session(current, db)
    return family, child


def verify_care_session(current, db):
    if not db.scalar(
        select(DeviceSession.scope_id).where(
            DeviceSession.scope_id == current[0].scope_id,
            DeviceSession.expires_at > func.clock_timestamp(),
        )
    ):
        raise HTTPException(401, "sign_in_required")


def bowel_history(db, family, child):
    rows = db.scalars(
        select(BowelRecord)
        .filter_by(family_id=family, child_id=child)
        .order_by(BowelRecord.occurred.desc(), BowelRecord.recorded.desc())
    )
    return BowelHistory(items=[BowelEntry.model_validate(r, from_attributes=True) for r in rows])


@router.post("/bowel-history", operation_id="bowelHistory")
def bowel_read(body: FeedScope, request: Request, current: Current, db: DB) -> BowelHistory:
    return bowel_history(db, *bowel_scope(body, request, current, db))


@router.post("/bowel-record", operation_id="bowelRecord")
def bowel_record(body: BowelRequest, request: Request, current: Current, db: DB) -> BowelHistory:
    actor = current[1].account_id
    key = f"bowel:{actor}:{body.request_id}"
    db.execute(select(func.pg_advisory_xact_lock(func.hashtextextended(key, 0))))
    family, child = bowel_scope(body, request, current, db)
    now = db.scalar(select(func.clock_timestamp()))
    if body.occurred > now:
        raise HTTPException(409, "care_time")
    row = db.scalar(select(BowelRecord).filter_by(author_id=actor, request_id=body.request_id))
    if row:
        if (row.family_id, row.child_id, row.target, row.occurred, row.note) != (
            family,
            child,
            body.target,
            body.occurred,
            body.note,
        ):
            raise HTTPException(409, "request_changed")
    else:
        db.add(
            BowelRecord(
                **body.model_dump(),
                family_id=family,
                child_id=child,
                author_id=actor,
                author=current[2].nickname,
                recorded=now,
            )
        )
        db.flush()
    result = bowel_history(db, family, child)
    db.commit()
    return result


def medication_history(body, request, current, db, *, write=False):
    # 饮食与睡眠邀请不授予任何用药权限。
    if "/" not in body.target:
        raise HTTPException(404, "care_unavailable")
    family, child, _, now = record_scope(body, request, current, db, write)
    actor = current[1].account_id
    if write:
        db.execute(
            select(func.pg_advisory_xact_lock(func.hashtextextended(f"med:{actor}:{body.id}", 0)))
        )
        family, child, _, now = record_scope(body, request, current, db, True)
        verify_care_session(current, db)
        row = db.get(MedicationShare, (body.id, actor))
        if row and row.target != body.target:
            raise HTTPException(409, "request_mismatch")
        if not row:
            row = MedicationShare(
                id=body.id,
                author_id=actor,
                author=current[2].nickname,
                family_id=family,
                child_id=child,
                target=body.target,
            )
            db.add(row)
        if isinstance(body, MedicationUpload):
            if (
                "\x00" in body.name
                or not body.name.strip()
                or not body.occurred <= body.confirmed <= now
            ):
                raise HTTPException(409, "care_time")
            values = (body.name, body.occurred, body.confirmed)
            if row.withdrawn or (row.name and values != (row.name, row.occurred, row.confirmed)):
                raise HTTPException(409, "request_mismatch")
            row.name, row.occurred, row.confirmed = values
        elif not row.withdrawn:
            # 先到的撤销也保留编号，拦截迟到的首次提交。
            row.withdrawn = now
        db.flush()
    verify_care_session(current, db)
    rows = db.scalars(
        select(MedicationShare)
        .where(
            MedicationShare.family_id == family,
            MedicationShare.child_id == child,
            MedicationShare.name.is_not(None),
        )
        .order_by(MedicationShare.occurred.desc(), MedicationShare.id)
    )
    result = MedicationHistory(
        items=[
            MedicationFact(
                id=r.id,
                mine=r.author_id == actor,
                author=r.author,
                name=r.name,
                occurred=r.occurred,
                confirmed=r.confirmed,
                withdrawn=r.withdrawn.isoformat() if r.withdrawn else "",
            )
            for r in rows
        ]
    )
    if write:
        db.commit()
    return result


@router.post("/medication-history", operation_id="medicationHistory")
def read_medication(
    body: FeedScope, request: Request, current: Current, db: DB
) -> MedicationHistory:
    return medication_history(body, request, current, db)


@router.post("/medication-share", operation_id="medicationShare")
def share_medication(
    body: MedicationUpload, request: Request, current: Current, db: DB
) -> MedicationHistory:
    return medication_history(body, request, current, db, write=True)


@router.post("/medication-withdraw", operation_id="medicationWithdraw")
def withdraw_medication(
    body: MedicationKey, request: Request, current: Current, db: DB
) -> MedicationHistory:
    return medication_history(body, request, current, db, write=True)


def checklist(body, current, db, *, sending, candidates=False):
    actor = current[1].account_id
    grant, _, now = current_grant(
        db, body.grant_id, actor, side="sender" if sending or candidates else "either"
    )
    if grant.manager_ref:
        raise HTTPException(404, "care_unavailable")
    if grant.status not in ("pending", "accepted") or (
        actor == grant.recipient_id and (grant.status != "accepted" or now < grant.starts_at)
    ):
        raise HTTPException(409, "care_inactive")
    if actor == grant.recipient_id and not grant.checklist:
        verify_care_session(current, db)
        return ChecklistResult(items=[], sent=False, version=0)
    start = grant.history_from or grant.starts_at
    scope = (db, grant.family_id, grant.child_id, start)
    items = []

    def add(key, at, detail, todo=False, ended=None):
        if start <= at < grant.ends_at:
            items.append(
                ChecklistItem(
                    key=key,
                    occurred=at.astimezone(UTC),
                    detail=detail,
                    todo=todo,
                    selected=False,
                    ended=ended.astimezone(UTC).isoformat() if ended else "",
                )
            )

    if grant.history_from and not grant.taken_at:
        add("take", grant.starts_at, "核对实记后确认接手", True)
    if grant.category == "sleep":
        data = sleep_state(*scope)
        for row in data.items:
            add(f"sleep:{row.sleep_id}", row.occurred, f"睡眠中 · {row.author}")
            add(f"wake:{row.sleep_id}", row.occurred, "与家人核对孩子是否已醒", True)
        for row in data.history:
            add(
                f"finished:{row.sleep_id}",
                row.occurred,
                f"入睡 · {row.author}，睡了 {asleep_minutes(row)} 分钟 · 醒来记录人 {row.end_author}",
                ended=row.ended,
            )
    elif grant.category == "food":
        for record in feed_list(*scope):
            if not record.merged_into:
                add(
                    f"feed:{record.id}",
                    record.occurred,
                    f"喂养 {record.amount:g} {record.unit} · {record.author}",
                )
    else:
        raise HTTPException(409, "care_inactive")
    verify_care_session(current, db)
    if db.scalar(select(func.clock_timestamp())) >= grant.ends_at:
        raise HTTPException(409, "care_expired")
    revision, _, previous = (grant.checklist or "0|").partition("|")
    version = int(revision)
    if sending:
        keys = {item.key for item in body.selection}
        if len(keys) != len(body.selection) or not keys.issubset({item.key for item in items}):
            raise HTTPException(409, "care_changed")
        value = ",".join(sorted(keys))
        if body.version == version:
            version += 1
            previous = value
            grant.checklist = f"{version}|{value}"
        elif body.version != version - 1 or previous != value:
            raise HTTPException(409, "care_changed")
    selected = set(previous.split(","))
    for item in items:
        item.selected = item.key in selected
    if grant.checklist and not candidates:
        items = [item for item in items if item.selected]
    result = ChecklistResult(items=items, sent=bool(grant.checklist), version=version)
    if sending:
        db.commit()
    return result


@router.post("/care-checklist", operation_id="careChecklist")
def read_checklist(body: CareRevocation, current: Current, db: DB) -> ChecklistResult:
    return checklist(body, current, db, sending=False)


@router.post("/care-checklist/send", operation_id="sendChecklist")
def send_checklist(body: ChecklistSend, current: Current, db: DB) -> ChecklistResult:
    return checklist(body, current, db, sending=True)


@router.post("/care-checklist/candidates", operation_id="checklistCandidates")
def checklist_candidates(body: CareRevocation, current: Current, db: DB) -> ChecklistResult:
    return checklist(body, current, db, sending=False, candidates=True)


@router.post("/temporary-care", operation_id="inviteTemporary")
def invite_temporary(
    body: TemporaryRequest, request: Request, current: Current, db: DB
) -> TemporaryResult:
    sender = current[1].account_id
    recipient = db.scalar(
        select(Account.account_id).where(Account.public_id == body.public_id, Account.active)
    )
    if not recipient or recipient == sender:
        raise HTTPException(404, "care_unavailable")
    lock_scope(db, sender, recipient, body.family_id)
    source = db.execute(
        temporary_scope(sender, recipient, body.family_id, lock=True).where(
            Membership.member_ref == body.child_ref,
            ChildManager.authorization_ref == body.recipient_ref,
        )
    ).one_or_none()
    if not source or source.roster_version != body.roster_version:
        raise HTTPException(409, "care_unavailable")
    verify_care_session(current, db)
    now = db.scalar(select(func.clock_timestamp()))
    history = (
        datetime.fromtimestamp(body.history_ms / 1000, UTC) if body.history_ms else body.starts_at
    )
    if body.ends_at <= now or not timedelta(0) <= body.starts_at - history <= timedelta(days=7):
        raise HTTPException(422, "care_time")
    fields = {
        "sender_id": sender,
        "recipient_id": recipient,
        "manager_ref": source.authorization_ref,
        "family_id": body.family_id,
        "child_id": source.child_id,
        "elder_id": source.elder_id,
        "category": body.category,
        "access": body.access,
        "starts_at": body.starts_at,
        "ends_at": body.ends_at,
        "history_from": history,
        "request_id": body.request_id,
    }
    grant = db.scalar(select(CareGrant).filter_by(sender_id=sender, request_id=body.request_id))
    if grant:
        if (
            any(getattr(grant, k) != v for k, v in fields.items())
            or not grant.code_hash
            or grant.status != "pending"
        ):
            raise HTTPException(409, "request_mismatch")
    else:
        if db.scalar(
            select(CareGrant.grant_id)
            .filter_by(
                sender_id=sender,
                recipient_id=recipient,
                family_id=body.family_id,
                child_id=source.child_id,
                category=body.category,
                manager_ref=source.authorization_ref,
            )
            .where(
                CareGrant.status.in_(("pending", "accepted")),
                CareGrant.ends_at > now,
                CareGrant.starts_at < body.ends_at,
                CareGrant.ends_at > body.starts_at,
                CareGrant.code_hash.is_(None)
                | (CareGrant.created_at > now - timedelta(minutes=10)),
            )
        ):
            raise HTTPException(409, "care_overlap")
        grant = CareGrant(grant_id=uuid4(), created_at=now, **fields)
        db.add(grant)
    code = digest(request, "temporary", str(grant.grant_id)).hex()[:12].upper()
    grant.code_hash = digest(request, "claim", code).hex()
    expires = min(grant.ends_at, grant.created_at + timedelta(minutes=10))
    if expires <= now:
        raise HTTPException(409, "care_expired")
    db.flush()
    result = TemporaryResult(
        invitation=present(grant, source, sender, now), code=code, expires_at=expires
    )
    db.commit()
    return result


@router.post("/temporary-care/claim", operation_id="claimTemporary")
def claim_temporary(body: CareCode, request: Request, current: Current, db: DB) -> CareInvitation:
    actor = current[1].account_id
    key = digest(request, "claim", body.code.upper()).hex()
    grant_id = db.scalar(select(CareGrant.grant_id).filter_by(recipient_id=actor, code_hash=key))
    if not grant_id:
        raise HTTPException(404, "care_unavailable")
    grant, source, now = current_grant(db, grant_id, actor, side="recipient")
    verify_care_session(current, db)
    if (
        grant.code_hash != key
        or grant.status != "pending"
        or now >= grant.created_at + timedelta(minutes=10)
    ):
        raise HTTPException(404, "care_unavailable")
    grant.code_hash = None
    result = present(grant, source, actor, now)
    db.commit()
    return result


def milk_history_for(db, family, child, start):
    query = select(MilkEvent).where(MilkEvent.family_id == family, MilkEvent.child_id == child)
    if start:
        query = query.where(MilkEvent.occurred >= start, MilkEvent.recorded >= start)
    rows = db.scalars(query.order_by(MilkEvent.occurred.desc(), MilkEvent.recorded.desc())).all()
    batches = {str(r.id): r.left_ml + r.right_ml for r in rows if r.kind == "吸奶"}
    for r in rows:
        if r.batch in batches:
            batches[r.batch] -= r.used
    return MilkHistory(
        items=[
            MilkEntry(**vars_for_milk(r), remaining=batches.get(str(r.id), 0))
            for r in rows
            if not r.batch or r.batch in batches
        ]
    )


def vars_for_milk(row):
    return {key: getattr(row, key) for key in MilkEntry.model_fields if key != "remaining"}


@router.post("/milk-history", operation_id="milkHistory")
def milk_history(body: FeedScope, request: Request, current: Current, db: DB) -> MilkHistory:
    family, child, start, _ = record_scope(body, request, current, db, False)
    return milk_history_for(db, family, child, start)


@router.post("/milk-record", operation_id="milkRecord")
def milk_record(body: MilkRequest, request: Request, current: Current, db: DB) -> MilkHistory:
    actor = current[1].account_id
    family, child, _, _ = record_scope(body, request, current, db, True)
    # Different care grants may draw from one batch. Serialize across all writers.
    for key in [f"milk:{family}:{child}", f"milk-request:{actor}:{body.request_id}"]:
        db.execute(select(func.pg_advisory_xact_lock(func.hashtextextended(key, 0))))
    family, child, start, now = record_scope(body, request, current, db, True)
    verify_care_session(current, db)
    if body.occurred > now or (start and body.occurred < start):
        raise HTTPException(409, "care_time")
    previous = db.scalar(
        select(MilkEvent).where(
            MilkEvent.author_id == actor, MilkEvent.request_id == body.request_id
        )
    )
    values = body.model_dump()
    if previous:
        if any(getattr(previous, k) != v for k, v in values.items()) or previous.child_id != child:
            raise HTTPException(409, "request_mismatch")
        return milk_history_for(db, family, child, start)
    if body.batch:
        rows = milk_history_for(db, family, child, start).items
        if not any(
            str(r.id) == body.batch and r.remaining >= body.used and r.recorded <= body.occurred
            for r in rows
        ):
            raise HTTPException(409, "milk_unavailable")
    db.add(
        MilkEvent(
            **values,
            family_id=family,
            child_id=child,
            author_id=actor,
            author=current[2].nickname,
            recorded=now,
        )
    )
    db.flush()
    result = milk_history_for(db, family, child, start)
    db.commit()
    return result
