from time import time
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import defer

from yangyang.identity.api import DB, Current
from yangyang.identity.models import Person
from yangyang.identity.schema import Model, Problem

from .admin import adult, members
from .models import Family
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


@router.post("/read", operation_id="readCalendar")
def read(body: CalendarSearch, current: Current, db: DB) -> Calendars:
    homes = []
    for me in db.scalars(select(M).where(M.person_id == current[2].person_id)):
        people = eligible(db, me.family_id)
        if me.member_ref not in people:
            continue
        events = []
        slots = []
        windows = []
        data = {
            r: CalendarEdit.model_validate(m.calendar["edit"])
            for r, m in people.items()
            if m.calendar
        }
        for ref, d in data.items():
            mine = ref == me.member_ref
            for e in d.events:
                if not mine and not any(g.ref == me.member_ref for g in e.guests):
                    continue
                if body.query.strip().casefold() not in e.title.casefold():
                    continue
                row = e.model_copy(
                    update={
                        "book": e.book if mine else "",
                        "guests": [g for g in e.guests if mine and g.ref in people],
                    }
                )
                events.append(
                    VisibleAppointment(
                        **row.model_dump(),
                        owner=ref,
                        changed=people[ref].calendar["changes"].get(e.key, 0),
                    )
                )
            for w in d.windows:
                if mine and w.ref in people:
                    windows.append(w)
                if w.ref == me.member_ref and not body.query.strip():
                    busy = [
                        e
                        for owner, other in data.items()
                        for e in other.events
                        if owner == ref or any(g.ref == ref for g in e.guests)
                    ]
                    slots.extend(free(ref, w, busy))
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
                books=data[me.member_ref].books if me.calendar else "",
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
    me.calendar = {**me.calendar, "edit": raw, "revision": body.revision + 1, "changes": changes}
    db.commit()


class CommonWeek(Model):
    owner: UUID
    peer: UUID
    monday: int
    zone: str
    action: str
    revision: int


class CommonResult(Model):
    saved: bool
    confirmed: bool
    slots: list[Slot]


@router.post("/common", operation_id="commonWeek")
def common(body: CommonWeek, current: Current, db: DB) -> CommonResult:
    pending = CommonResult(saved=False, confirmed=False, slots=[])
    day = 86400000
    start = body.monday
    end = start + 7 * day
    if (
        body.zone != "Asia/Shanghai"
        or (start + 8 * 3600000) % (7 * day) != 4 * day
        or body.owner == body.peer
        or body.action not in ("check", "allow", "revoke")
    ):
        return pending
    fid = db.scalar(
        select(M.family_id).where(M.member_ref == body.owner, M.person_id == current[2].person_id)
    )
    if not fid:
        return pending
    # Lock in stable order before inspecting either grant or event snapshot.
    rows = db.execute(
        select(M, M.calendar["common"])
        .options(defer(M.calendar))
        .where(M.family_id == fid)
        .order_by(M.member_ref)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    people = {m.member_ref: m for m, _ in rows if adult(db, m)}
    consent = {m.member_ref: grants or [] for m, grants in rows}
    me = people.get(body.owner)
    peer = people.get(body.peer)
    if not me or not peer or me.person_id != current[2].person_id or me.person_id == peer.person_id:
        return pending
    now = int(time() * 1000)
    if body.action != "check":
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
        return CommonResult(saved=True, confirmed=False, slots=[])
    if (
        end <= now
        or [str(body.peer), start, body.zone] not in consent[body.owner]
        or [str(body.owner), start, body.zone] not in consent[body.peer]
    ):
        return pending
    pair = {body.owner, body.peer}
    busy = [
        e
        for ref, member in people.items()
        if member.calendar
        for e in CalendarEdit.model_validate(member.calendar["edit"]).events
        if ref in pair or any(g.ref in pair for g in e.guests)
    ]
    window = Slot(ref=body.owner, start=max(start, now), end=end)
    return CommonResult(saved=False, confirmed=True, slots=list(free(body.owner, window, busy)))
