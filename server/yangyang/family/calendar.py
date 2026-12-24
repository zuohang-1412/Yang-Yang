from time import time
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request
from pydantic import Field
from sqlalchemy import select, text
from sqlalchemy.orm import defer

from yangyang.identity.api import DB, Current, digest
from yangyang.identity.models import Person
from yangyang.identity.schema import Model, Problem

from .admin import adult, members
from .models import Family, Partnership
from .models import Membership as M

router = APIRouter(
    prefix="/v1/calendar", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)


class CalendarRef(Model):
    ref: UUID


class CalendarMember(CalendarRef):
    name: str


class Slot(CalendarRef):
    start: int
    end: int


class Appointment(Model):
    key: str = Field(min_length=1, max_length=64)
    book: str
    title: str = Field(min_length=1, max_length=120)
    place: str = Field(max_length=120)
    start: int
    end: int
    day: bool
    first: int = Field(ge=0, le=10080)
    second: int = Field(ge=0, le=10080)
    guests: list[CalendarRef]


class CalendarEdit(Model):
    owner: UUID
    revision: int
    books: str = Field(max_length=1000)
    events: list[Appointment] = Field(max_length=500)
    windows: list[Slot] = Field(max_length=100)


class VisibleAppointment(Appointment):
    owner: UUID
    changed: int


class CalendarHome(Model):
    grants: list[Slot]
    self_ref: UUID
    name: str
    people: list[CalendarMember]
    revision: int
    books: str
    events: list[VisibleAppointment]
    slots: list[Slot]
    windows: list[Slot]


class Calendars(Model):
    items: list[CalendarHome]


class CalendarSearch(Model):
    query: str


def eligible(db, fid):
    return {m.member_ref: m for m in members(db, fid) if adult(db, m)}


def free(ref, w, events):
    left = w.start
    for e in sorted(events, key=lambda e: e.start):
        if e.start >= w.end:
            break
        if left < e.start:
            yield Slot(ref=ref, start=left, end=e.start)
        left = max(left, e.end)
    if left < w.end:
        yield Slot(ref=ref, start=left, end=w.end)


def participants(db, fid):
    rows = db.scalars(
        select(M)
        .options(defer(M.calendar, raiseload=True))
        .where(M.family_id == fid)
        .order_by(M.joined_at, M.member_ref)
    )
    return {m.member_ref: m for m in rows if adult(db, m)}


def availability(db, people, viewer, target, start=0, end=4200000000000):
    # PostgreSQL projects only time bounds. Clip occupied intervals before returning them.
    rows = db.execute(
        text("""
        WITH allowed AS (
          SELECT greatest(:start,(w->>'start')::bigint) AS lo, least(:end,(w->>'end')::bigint) AS hi
          FROM memberships m, json_array_elements(m.calendar->'edit'->'windows') w
          WHERE m.member_ref=:target AND w->>'ref'=:viewer
        ), occupied AS (
          SELECT (e->>'start')::bigint AS a, (e->>'end')::bigint AS b
          FROM memberships m, json_array_elements(m.calendar->'edit'->'events') e
          WHERE m.member_ref=ANY(:refs) AND (m.member_ref=:target OR EXISTS (
            SELECT FROM json_array_elements(e->'guests') g WHERE g->>'ref'=:guest))
        )
        SELECT lo,hi,greatest(lo,a),least(hi,b),a IS NOT NULL
        FROM allowed LEFT JOIN occupied ON a<hi AND b>lo WHERE lo<hi
    """),
        {
            "start": start,
            "end": end,
            "target": target,
            "viewer": str(viewer),
            "refs": list(people),
            "guest": str(target),
        },
    )
    windows = {}
    for lo, hi, a, b, occupied in rows:
        events = windows.setdefault((lo, hi), [])
        if occupied:
            events.append(Slot(ref=target, start=a, end=b))
    for (lo, hi), events in windows.items():
        window = Slot(ref=target, start=lo, end=hi)
        yield window, list(free(target, window, events))


class MealGuest(CalendarRef):
    owner: UUID


class MealSelection(Model):
    start: int
    end: int
    guests: list[MealGuest] = Field(min_length=2, max_length=50)


class MealTimes(Model):
    allowed: list[Slot]
    available: list[Slot]


@router.post("/meal", operation_id="mealTimes")
def meal(body: MealSelection, current: Current, db: DB) -> MealTimes:
    if not 0 < body.start < body.end < 4200000000000:
        raise HTTPException(422, "range")
    owners = {g.owner for g in body.guests}
    if len(owners) < 2 or len({g.ref for g in body.guests}) != len(body.guests):
        raise HTTPException(422, "selection")
    homes = {
        m.member_ref: participants(db, m.family_id)
        for m in db.scalars(
            select(M)
            .options(defer(M.calendar))
            .where(M.person_id == current[2].person_id, M.member_ref.in_(owners))
        )
    }
    result = MealTimes(allowed=[], available=[])
    for guest in body.guests:
        people = homes.get(guest.owner, {})
        if guest.owner not in people or guest.ref not in people or guest.ref == guest.owner:
            raise HTTPException(404, "member")
        for w, slots in availability(db, people, guest.owner, guest.ref, body.start, body.end):
            result.allowed.append(w)
            result.available.extend(slots)
    return result


@router.post("/read", operation_id="readCalendar")
def read(body: CalendarSearch, current: Current, db: DB) -> Calendars:
    homes = []
    for me in db.scalars(
        select(M).where(M.person_id == current[2].person_id).order_by(M.joined_at, M.member_ref)
    ):
        people = participants(db, me.family_id)
        if me.member_ref not in people:
            continue
        events = []
        slots = []
        own = me.calendar.get("edit", {})
        windows = [Slot(**w) for w in own.get("windows", []) if UUID(w["ref"]) in people]
        for ref in people:
            if ref != me.member_ref and not body.query.strip():
                for _, gaps in availability(db, people, me.member_ref, ref):
                    slots.extend(gaps)
        visible = db.execute(
            text("""
            SELECT m.member_ref,e,m.calendar->'changes'->>(e->>'key')
            FROM memberships m, json_array_elements(m.calendar->'edit'->'events') e
            WHERE m.member_ref=ANY(:refs) AND (m.member_ref=:me OR EXISTS (
                SELECT FROM json_array_elements(e->'guests') g WHERE g->>'ref'=:viewer))
        """),
            {"refs": list(people), "me": me.member_ref, "viewer": str(me.member_ref)},
        )
        for ref, raw, changed in visible:
            if body.query.strip().casefold() not in raw["title"].casefold():
                continue
            if ref != me.member_ref:
                raw.update(book="", guests=[])
            else:
                raw["guests"] = [g for g in raw["guests"] if UUID(g["ref"]) in people]
            events.append(VisibleAppointment(**raw, owner=ref, changed=int(changed or 0)))
        homes.append(
            CalendarHome(
                grants=[
                    Slot(ref=r, start=w, end=w + 604800000)
                    for r, w, z in me.calendar.get("common", [])
                    if UUID(r) in people
                    and z == "Asia/Shanghai"
                    and w + 604800000 > int(time() * 1000)
                ],
                self_ref=me.member_ref,
                name=db.get(Family, me.family_id).name,
                people=[
                    CalendarMember(ref=r, name=db.get(Person, m.person_id).nickname)
                    for r, m in people.items()
                ],
                revision=me.calendar.get("revision", 0),
                books=own.get("books", ""),
                events=events,
                slots=slots,
                windows=windows,
            )
        )
    return Calendars(items=homes)


@router.post("/save", operation_id="saveCalendar", status_code=204)
def save(body: CalendarEdit, current: Current, db: DB):
    me = db.scalar(
        select(M)
        .where(M.member_ref == body.owner, M.person_id == current[2].person_id)
        .with_for_update()
    )
    if not me or not adult(db, me):
        raise HTTPException(404, "calendar")
    raw = body.model_dump(mode="json")
    if raw == me.calendar.get("edit"):
        return
    if body.revision != me.calendar.get("revision", 0):
        raise HTTPException(409, "refresh")
    targets = set(eligible(db, me.family_id)) - {body.owner}
    books = body.books.splitlines()
    previous = {e["key"]: e for e in me.calendar.get("edit", {}).get("events", [])}
    changes = {}
    if len(set(books)) != len(books) or any(not b.strip() for b in books):
        raise HTTPException(422, "books")
    for item in [*body.events, *body.windows]:
        if not 0 < item.start < item.end < 4200000000000:
            raise HTTPException(422, "range")
    for w in body.windows:
        if w.ref not in targets:
            raise HTTPException(404, "member")
    for e in body.events:
        if (
            e.key in changes
            or e.book not in books
            or not e.title.strip()
            or (e.first and e.first == e.second)
        ):
            raise HTTPException(422, "event")
        if any(g.ref not in targets for g in e.guests):
            raise HTTPException(404, "member")
        old = previous.get(e.key)
        moved = old and (old["start"], old["end"], old["day"]) != (e.start, e.end, e.day)
        changes[e.key] = (
            body.revision + 1 if moved else me.calendar.get("changes", {}).get(e.key, 0)
        )
    epochs = dict(me.calendar.get("epochs", {}))
    for event in raw["events"]:
        if event != previous.get(event["key"]):
            epochs[event["key"]] = body.revision + 1
    me.calendar = {
        **me.calendar,
        "epochs": epochs,
        "edit": raw,
        "revision": body.revision + 1,
        "changes": changes,
    }
    db.commit()


class CommonWeek(Model):
    owner: UUID
    peer: UUID
    monday: int
    zone: str
    action: str
    revision: int


class PersonalPlan(Model):
    week: CommonWeek
    operation: UUID
    source: str
    start: int
    end: int
    title: str = Field(max_length=120)
    manual: bool


class CommonResult(Model):
    source: str
    saved: bool
    confirmed: bool
    slots: list[Slot]


@router.post("/common", operation_id="commonWeek")
def common(body: CommonWeek, current: Current, db: DB, request: Request) -> CommonResult:
    return evaluate(body, current, db, request, None)


@router.post("/personal", operation_id="personalPlan")
def personal(body: PersonalPlan, current: Current, db: DB, request: Request) -> CommonResult:
    return evaluate(body.week, current, db, request, body)


def evaluate(body, current, db, request, plan):
    pending = CommonResult(source="", saved=False, confirmed=False, slots=[])
    day = 86400000
    start = body.monday
    end = start + 7 * day
    if (
        body.zone != "Asia/Shanghai"
        or (start + 8 * 3600000) % (7 * day) != 4 * day
        or (body.owner == body.peer and body.action != "status")
        or body.action
        not in (("confirm", "status", "probe") if plan else ("check", "allow", "revoke"))
    ):
        return pending
    fid = db.scalar(
        select(M.family_id).where(M.member_ref == body.owner, M.person_id == current[2].person_id)
    )
    if not fid:
        return pending
    # Lock in stable order before inspecting either grant or event snapshot.
    private = plan and (plan.manual or body.action == "status")
    rows = db.execute(
        select(M, M.member_ref if private else M.calendar["common"])
        .options(defer(M.calendar))
        .where(M.family_id == fid)
        .order_by(M.member_ref)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    people = {m.member_ref: m for m, _ in rows if adult(db, m)}
    consent = {} if private else {m.member_ref: grants or [] for m, grants in rows}
    me = people.get(body.owner)
    peer = people.get(body.peer)
    if not me or me.person_id != current[2].person_id:
        return pending
    if body.action != "status" and (not peer or me.person_id == peer.person_id):
        return pending
    now = int(time() * 1000)
    if plan:
        operation = str(plan.operation)
        receipts = me.calendar.get("personal", {})
        probe = body.action == "probe"
        original = plan.model_copy(update={"week": body.model_copy(update={"action": "confirm"})})
        fingerprint = digest(request, "personal", original.model_dump_json()).hex()
        reservations = me.calendar.get("reservations", {})
        if body.action != "status" and reservations.get(operation, fingerprint) != fingerprint:
            return pending
        if operation in receipts:
            receipt = receipts[operation]
            if body.action != "status" and receipt != fingerprint:
                return pending
            return CommonResult(source="", saved=bool(receipt), confirmed=True, slots=[])
        if body.action == "status":
            # Serialize a negative receipt with any delayed confirm. No calendar
            # version, event or permission changes when retiring this operation.
            edit = me.calendar.get("edit") or CalendarEdit(
                owner=body.owner, revision=0, books="", events=[], windows=[]
            ).model_dump(mode="json")
            me.calendar = {
                "changes": {},
                **me.calendar,
                "edit": edit,
                "personal": {**receipts, operation: False},
            }
            db.commit()
            return CommonResult(source="", saved=False, confirmed=True, slots=[])
        if body.revision != me.calendar.get("revision", 0):
            return pending
    elif body.action != "check":
        if body.revision != me.calendar.get("revision", 0):
            return pending
        if body.action == "allow" and not now < end <= 4200000000000:
            return pending
        edit = me.calendar.get("edit") or CalendarEdit(
            owner=body.owner, revision=0, books="", events=[], windows=[]
        ).model_dump(mode="json")
        grant = [str(body.peer), start, body.zone]
        grants = [g for g in me.calendar.get("common", []) if g[1] + 7 * day > now and g != grant]
        if body.action == "allow":
            if len(grants) >= 100:
                return pending
            grants.append(grant)
        me.calendar = {
            "changes": {},
            **me.calendar,
            "edit": edit,
            "revision": body.revision + 1,
            "common": grants,
        }
        db.commit()
        return CommonResult(source="", saved=True, confirmed=False, slots=[])
    manual = plan and plan.manual
    if not manual and (
        end <= now
        or [str(body.peer), start, body.zone] not in consent[body.owner]
        or [str(body.owner), start, body.zone] not in consent[body.peer]
    ):
        return pending
    pair = {body.owner} if manual else {body.owner, body.peer}
    busy = [
        e
        for ref, member in people.items()
        if not manual and member.calendar
        for e in CalendarEdit.model_validate(member.calendar["edit"]).events
        if e.start < end and e.end > start
        if ref in pair or any(g.ref in pair for g in e.guests)
    ]
    window = Slot(ref=body.owner, start=max(start, now), end=end)
    slots = list(free(body.owner, window, busy))
    # Bind the snapshot, not the moving lower bound of this week's free time.
    versions = (
        [(str(r), m.calendar.get("revision", 0)) for r, m in people.items() if r in pair]
        if not manual
        else []
    )
    source = digest(request, "common", str((body.owner, body.peer, start, versions, busy))).hex()
    if not plan:
        return CommonResult(source=source, saved=False, confirmed=True, slots=slots)
    if (
        not plan.title.strip()
        or plan.end - plan.start != 1800000
        or plan.start % 60000
        or (manual and plan.source)
        or end > 4200000000000
        or (not manual and plan.source != source)
        or not any(s.start <= plan.start < plan.end <= s.end for s in slots)
    ):
        return pending
    edit = (
        CalendarEdit.model_validate(me.calendar["edit"])
        if me.calendar
        else CalendarEdit(owner=body.owner, revision=0, books="", events=[], windows=[])
    )
    if len(edit.events) >= 500 or any(e.key == operation for e in edit.events):
        return pending
    if probe:
        # Reserve the exact confirmed payload under the same row lock as writes.
        # Legacy status still retires a missing ID permanently.
        if operation not in reservations:
            me.calendar = {
                "changes": {},
                **me.calendar,
                "edit": edit.model_dump(mode="json"),
                "reservations": {**reservations, operation: fingerprint},
            }
            db.commit()
        return CommonResult(source="retry", saved=False, confirmed=True, slots=[])
    edit.books = edit.books or "个人"
    edit.revision = body.revision
    edit.events.append(
        Appointment(
            key=operation,
            book=edit.books.splitlines()[0],
            title=plan.title.strip(),
            place="",
            start=plan.start,
            end=plan.end,
            day=False,
            first=0,
            second=0,
            guests=[],
        )
    )
    me.calendar = {
        "changes": {},
        **me.calendar,
        "edit": edit.model_dump(mode="json"),
        "revision": body.revision + 1,
        "reservations": {k: v for k, v in reservations.items() if k != operation},
        "personal": {**receipts, operation: fingerprint},
    }
    db.commit()
    return CommonResult(source="", saved=True, confirmed=False, slots=[])


class ScheduleRequest(Model):
    owner: UUID
    action: str
    token: str


class ScheduleCard(Model):
    token: str
    sender: str
    recipient: str
    incoming: bool
    title: str
    place: str
    start: int
    end: int
    day: bool
    state: str


class ScheduleBox(Model):
    family: str
    cards: list[ScheduleCard]


class MealInvitation(MealGuest):
    start: int
    token: str


def invitation_members(body, current, db):
    fid = db.scalar(
        select(M.family_id).where(M.member_ref == body.owner, M.person_id == current[2].person_id)
    )
    if not fid:
        raise HTTPException(404, "family")
    family = db.scalar(select(Family).where(Family.family_id == fid).with_for_update())
    rows = db.scalars(
        select(M)
        .where(M.family_id == fid)
        .order_by(M.member_ref)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    people = {m.member_ref: m for m in rows if adult(db, m)}
    me = people.get(body.owner)
    if not me or me.person_id != current[2].person_id:
        raise HTTPException(404, "member")

    pair = db.scalar(select(Partnership).where(Partnership.family_id == fid).with_for_update())
    allowed = bool(
        pair and not pair.ended_at and not pair.first_stopped and not pair.second_stopped
    )
    return family, people, me, allowed


def identity(db, m):
    from yangyang.identity.models import Account

    p = db.get(Person, m.person_id)
    return f"{p.nickname} · {db.get(Account, p.account_id).public_id}"


def meal_token(request, family, sender, target, start, db):
    source = (
        family.family_id,
        family.name,
        family.roster_version,
        sender.member_ref,
        identity(db, sender),
        target.member_ref,
        identity(db, target),
        start,
    )
    return digest(request, "meal-v1", str(source)).hex()


@router.post("/meal-invite", operation_id="mealInvite")
def invite_meal(body: MealInvitation, current: Current, db: DB, request: Request) -> ScheduleCard:
    family, people, me, allowed = invitation_members(body, current, db)
    target = people.get(body.ref)
    if not allowed or not target or target == me or not 0 < body.start < 4199992800000:
        raise HTTPException(409, "refresh")
    token = meal_token(request, family, me, target, body.start, db)
    history = me.calendar.get("invitations", {})
    state = history.get(token, {}).get("state", "preview")
    card = ScheduleCard(
        token=token,
        sender=identity(db, me),
        recipient=identity(db, target),
        incoming=False,
        title="一起聚餐",
        place="",
        start=body.start,
        end=body.start + 7200000,
        day=False,
        state=state,
    )
    if body.token:
        if body.token != token:
            raise HTTPException(409, "refresh")
        if state == "preview":
            card = card.model_copy(update={"state": "pending"})
            record = card.model_dump(exclude={"token", "sender", "incoming"})
            edit = CalendarEdit(owner=body.owner, revision=0, books="", events=[], windows=[])
            me.calendar = {
                "edit": edit.model_dump(mode="json"),
                "changes": {},
                **me.calendar,
                "invitations": {**history, token: record},
                "meals": {**me.calendar.get("meals", {}), token: str(body.ref)},
            }
            db.commit()
    return card


@router.post("/invitations", operation_id="scheduleInvitations")
def invitations(body: ScheduleRequest, current: Current, db: DB, request: Request) -> ScheduleBox:

    family, people, me, allowed = invitation_members(body, current, db)
    fid = family.family_id
    cards = []
    matched = False
    for sender in people.values():
        history = sender.calendar.get("invitations", {})
        events = [(raw, None) for raw in sender.calendar.get("edit", {}).get("events", [])]
        if allowed:
            for key, recipient in sender.calendar.get("meals", {}).items():
                target = people.get(UUID(recipient))
                record = history[key]
                if (
                    target
                    and me in (sender, target)
                    and key == meal_token(request, family, sender, target, record["start"], db)
                ):
                    event = Appointment(
                        key=key,
                        book="个人",
                        title=record["title"],
                        place="",
                        start=record["start"],
                        end=record["end"],
                        day=False,
                        first=0,
                        second=0,
                        guests=[],
                    )
                    events.append((event.model_dump(), target))
        for raw, meal_target in events:
            e = Appointment.model_validate(raw)
            if e.guests or e.key in sender.calendar.get("copies", []):
                continue
            for ref, target in people.items():
                if target == sender or me not in (target, sender):
                    continue
                if meal_target and target != meal_target:
                    continue
                source = (
                    fid,
                    family.name,
                    family.roster_version,
                    sender.calendar.get("epochs", {}).get(e.key, 0),
                    sender.member_ref,
                    identity(db, sender),
                    ref,
                    identity(db, target),
                    raw,
                )
                token = e.key if meal_target else digest(request, "schedule", str(source)).hex()
                record = history.get(token, {})
                state = record.get("state", "preview")
                if target == me and state in ("preview", "withdrawn"):
                    continue
                if body.token == token and body.action != "read":
                    matched = True
                    transition = {
                        ("preview", True, "send"): "pending",
                        ("pending", True, "withdraw"): "withdrawn",
                        ("pending", False, "accept"): "accepted",
                        ("pending", False, "decline"): "declined",
                    }.get((state, sender == me, body.action))
                    if transition == "accepted":
                        edit = (
                            CalendarEdit.model_validate(me.calendar["edit"])
                            if me.calendar
                            else CalendarEdit(
                                owner=body.owner, revision=0, books="", events=[], windows=[]
                            )
                        )
                        if len(edit.events) >= 500 or any(x.key == token for x in edit.events):
                            raise HTTPException(409, "calendar")
                        edit.books = edit.books or "个人"
                        edit.revision = me.calendar.get("revision", 0)
                        edit.events.append(
                            e.model_copy(
                                update={
                                    "key": token,
                                    "book": edit.books.splitlines()[0],
                                    "first": 0,
                                    "second": 0,
                                }
                            )
                        )
                        me.calendar = {
                            "changes": {},
                            **me.calendar,
                            "edit": edit.model_dump(mode="json"),
                            "revision": edit.revision + 1,
                            "copies": [*me.calendar.get("copies", []), token],
                        }
                    if transition:
                        state = transition
                        sender.calendar = {
                            **sender.calendar,
                            "invitations": {
                                **history,
                                token: {
                                    "state": state,
                                    "recipient": identity(db, target),
                                    "title": e.title,
                                    "place": e.place,
                                    "start": e.start,
                                    "end": e.end,
                                    "day": e.day,
                                },
                            },
                        }
                cards.append(
                    ScheduleCard(
                        token=token,
                        sender=identity(db, sender),
                        recipient=identity(db, target),
                        incoming=target == me,
                        title=e.title,
                        place=e.place,
                        start=e.start,
                        end=e.end,
                        day=e.day,
                        state=state,
                    )
                )
    if body.action != "read" and not matched:
        raise HTTPException(409, "refresh")
    live = {c.token for c in cards}
    for key, record in me.calendar.get("invitations", {}).items():
        if key not in live:
            old = dict(record)
            if old["state"] == "pending":
                old["state"] = "expired"
            cards.append(ScheduleCard(token=key, sender=identity(db, me), incoming=False, **old))
    result = ScheduleBox(family=family.name, cards=cards)
    db.commit()
    return result


class DepartureDraft(Model):
    nonce: UUID
    owner: UUID
    recipient: UUID
    start: int = Field(gt=0, lt=4200000000000)
    place: str = Field(min_length=1, max_length=100)
    token: str = Field(max_length=64)


class DepartureCard(Model):
    token: str
    incoming: bool
    peer: str
    start: int
    place: str
    state: str


class DepartureList(Model):
    cards: list[DepartureCard]


def departure_token(request, family, sender, target, start, place, db):
    context = meal_token(request, family, sender, target, start, db)
    return digest(request, "departure-v1", context + place).hex()


@router.post("/departure", operation_id="departurePreview")
def departure_preview(
    body: DepartureDraft, current: Current, db: DB, request: Request
) -> DepartureCard:
    family, people, me, allowed = invitation_members(body, current, db)
    target = people.get(body.recipient)
    if (
        not allowed
        or not target
        or target == me
        or not body.place.strip()
        or not body.place.isprintable()
    ):
        raise HTTPException(409, "refresh")
    token = departure_token(
        request, family, me, target, body.start, str(body.nonce) + body.place, db
    )
    if body.start <= time() * 1000:
        raise HTTPException(409, "refresh")
    state = "preview"
    if body.token:
        if body.token != token:
            raise HTTPException(409, "refresh")
        record = me.departures.get(token)
        if record:
            state = record["state"]
        else:
            if any(
                r["nonce"] == str(body.nonce)
                or (
                    r["state"] in ("pending", "accepted")
                    and r["recipient"] == str(target.member_ref)
                    and r["start"] == body.start
                    and r["place"] == body.place
                )
                for r in me.departures.values()
            ):
                raise HTTPException(409, "refresh")
            state = "pending"
            me.departures = {
                **me.departures,
                token: {
                    "nonce": str(body.nonce),
                    "recipient": str(target.member_ref),
                    "start": body.start,
                    "place": body.place,
                    "state": state,
                },
            }
    card = DepartureCard(
        token=token,
        incoming=False,
        peer=identity(db, target),
        start=body.start if state in ("preview", "pending", "accepted") else 0,
        place=body.place if state in ("preview", "pending", "accepted") else "",
        state=state,
    )
    db.commit()
    return card


@router.post("/departures", operation_id="departureTasks")
def departure_tasks(
    body: ScheduleRequest, current: Current, db: DB, request: Request
) -> DepartureList:
    _family, people, me, allowed = invitation_members(body, current, db)
    if not allowed:
        raise HTTPException(409, "refresh")
    cards = []
    matched = False
    for sender in people.values():
        for token, entry in sender.departures.items():
            target = people.get(UUID(entry["recipient"]))
            if not target or me not in (sender, target):
                continue
            start, place = entry["start"], entry["place"]

            incoming = me == target
            state = entry["state"]
            if state == "pending" and start <= time() * 1000:
                state = "expired"
            if body.action != "read" and body.token == token:
                matched = True
                transition = {
                    ("pending", True, "accept"): "accepted",
                    ("pending", True, "decline"): "declined",
                    ("pending", False, "withdraw"): "withdrawn",
                    ("accepted", True, "cancel"): "cancelled",
                    ("accepted", False, "cancel"): "cancelled",
                }.get((state, incoming, body.action))
                if not transition:
                    raise HTTPException(409, "refresh")
                state = transition
                sender.departures = {**sender.departures, token: {**entry, "state": state}}
            if state not in ("pending", "accepted"):
                start, place = 0, ""
            cards.append(
                DepartureCard(
                    token=token,
                    incoming=incoming,
                    peer=identity(db, sender if incoming else target),
                    start=start,
                    place=place,
                    state=state,
                )
            )
    if body.action != "read" and not matched:
        raise HTTPException(409, "refresh")
    db.commit()
    return DepartureList(cards=cards)
