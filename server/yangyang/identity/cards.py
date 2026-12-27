"""Private opening snapshots. Private payment links."""

from base64 import b64decode
from collections import Counter
from datetime import UTC, datetime, timedelta, timezone
from io import BytesIO
from typing import Literal
from uuid import UUID, uuid5

from fastapi import APIRouter, HTTPException
from PIL import Image
from pydantic import Field, field_validator
from sqlalchemy import JSON, ForeignKey, ForeignKeyConstraint, UniqueConstraint, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.family.admin import adult
from yangyang.family.expenses import (
    Expense,
    ExpenseInput,
    ExpenseUse,
    Refund,
    Review,
    add_entry,
    lock_relation,
)
from yangyang.family.models import Partnership

from .api import DB, Current, lock_self
from .schema import Model, Problem

router = APIRouter(prefix="/v1/me/cards", responses={422: {"model": Problem}})


class Opening(Base):
    __tablename__ = "card_openings"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    card: Mapped[UUID] = mapped_column(primary_key=True)
    snapshot: Mapped[dict] = mapped_column(JSON)


class CardOpening(Model):
    card: UUID
    name: str = Field(max_length=48)
    merchant: str = Field(max_length=48)
    barcode: str = Field(max_length=128)
    face: str = Field(max_length=700000)
    amount: int = Field(strict=True, ge=0, le=2147483647)
    unit: Literal["cent", "visit"]
    form: Literal["实体", "虚拟", "礼品"]

    @field_validator("name", "merchant", "barcode")
    @classmethod
    def label(cls, value, info):
        if (info.field_name != "barcode" and not value.strip()) or not value.isprintable():
            raise ValueError
        return value.strip()

    @field_validator("face")
    @classmethod
    def photo(cls, value):
        if value:
            try:
                with Image.open(
                    BytesIO(b64decode(value, validate=True)), formats=["PNG", "JPEG"]
                ) as image:
                    if max(image.size) > 2048 or image.is_animated:
                        raise ValueError
                    image.load()
            except (OSError, SyntaxError, Image.DecompressionBombError, OverflowError) as exc:
                raise ValueError from exc
        return value


class Recharge(Base):
    __tablename__ = "card_recharges"
    __table_args__ = (
        ForeignKeyConstraint(
            ["owner", "card"], ["card_openings.owner", "card_openings.card"], ondelete="CASCADE"
        ),
        UniqueConstraint("owner", "payment"),
    )
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    card: Mapped[UUID]
    payment: Mapped[UUID]
    payload: Mapped[dict] = mapped_column(JSON)


class CardCharge(Model):
    card: UUID
    operation: UUID
    relation: UUID
    payment: UUID
    before: int = Field(strict=True, ge=0, le=2147483647)
    amount: int = Field(strict=True, gt=0, le=2147483647)
    create: bool = Field(strict=True)


class CardRedemption(CardCharge):
    original: int = Field(strict=True, gt=0, le=2147483647)
    coupon: int = Field(strict=True, ge=0, le=2147483647)
    cash: int = Field(strict=True, ge=0, le=2147483647)


class CardReceipt(CardCharge):
    original: int
    coupon: int
    cash: int
    recorded: str

    @property
    def delta(self):
        return -self.amount if self.original else self.amount

    refunded: bool


class Correction(Model):
    reason: str = Field(max_length=80, pattern=r"\S")


class CardAdjustment(Correction):
    card: UUID
    operation: UUID
    before: int = Field(strict=True, ge=0, le=2147483647)
    after: int = Field(strict=True, ge=0, le=2147483647)


class AdjustmentReceipt(CardAdjustment):
    recorded: str
    actor: UUID


def adjusted(snapshot):
    return snapshot["amount"] + sum(
        a["after"] - a["before"] for a in snapshot.get("adjustments", [])
    )


@router.post("/adjust", operation_id="adjustCard", status_code=204)
def adjust(body: CardAdjustment, current: Current, db: DB):
    account, person = lock_self(db, current)
    owner = account.account_id
    row = db.get(Opening, (owner, body.card))
    conflict = HTTPException(409, "charge_conflict")
    if not row or body.before == body.after:
        raise conflict
    saved = row.snapshot.get("adjustments", [])
    payload = body.model_dump(mode="json")
    for a in saved:
        if a["operation"] == payload["operation"]:
            if not payload.items() <= a.items():
                raise conflict
            return
    if (
        adjusted(row.snapshot)
        + sum(r.delta for r in history(db, owner, person.person_id) if r.card == body.card)
        != body.before
    ):
        raise conflict
    row.snapshot = row.snapshot | {
        "adjustments": [
            *saved,
            payload | {"recorded": datetime.now(UTC).isoformat(), "actor": str(person.person_id)},
        ]
    }
    db.commit()


class CardShelf(Model):
    adjustments: list[AdjustmentReceipt]
    items: list[CardOpening]
    history: list[CardReceipt]


def history(db, owner, me):
    refunded = (
        select(Refund)
        .where(Refund.original_author == me, Refund.original_operation == Recharge.payment)
        .exists()
    )
    return [
        CardReceipt.model_validate(
            {"original": 0, "coupon": 0, "cash": payload["amount"], "recorded": ""}
            | payload
            | {"refunded": flag and payload.get("cash", 1) > 0}
        )
        for payload, flag in db.execute(
            select(Recharge.payload, refunded).where(Recharge.owner == owner)
        )
    ]


@router.get("", operation_id="myCards")
def cards(current: Current, db: DB) -> CardShelf:
    owner = current[1].account_id
    items = list(
        db.scalars(select(Opening.snapshot).where(Opening.owner == owner).order_by(Opening.card))
    )
    receipts = history(db, owner, current[2].person_id)
    totals = Counter()
    for r in receipts:
        totals[str(r.card)] += r.delta
    return CardShelf(
        adjustments=[a for s in items for a in s.get("adjustments", [])],
        items=[
            {k: v for k, v in s.items() if k != "adjustments"}
            | {"amount": adjusted(s) + totals[s["card"]]}
            for s in items
        ],
        history=sorted(receipts, key=lambda r: (r.recorded, r.before), reverse=True),
    )


@router.post("/recharge", operation_id="rechargeCard", status_code=204)
def recharge(body: CardCharge, current: Current, db: DB):
    return post_movement(body, current, db)


@router.post("/redeem", operation_id="redeemCard", status_code=204)
def redeem(body: CardRedemption, current: Current, db: DB):
    if body.original != body.amount + body.cash + body.coupon or (
        not body.cash and not body.create
    ):
        raise HTTPException(422, "invalid_input")
    return post_movement(body, current, db)


def post_movement(body: CardCharge | CardRedemption, current, db):
    account, person = lock_self(db, current)
    owner = account.account_id
    me = person.person_id
    conflict = HTTPException(409, "charge_conflict")
    payload = body.model_dump(mode="json")
    old = db.get(Recharge, (owner, body.operation))
    if old:
        if {k: v for k, v in old.payload.items() if k != "recorded"} != payload:
            raise conflict
        return
    card = db.get(Opening, (owner, body.card))
    if not card or card.snapshot["unit"] != "cent":
        raise conflict
    rows = history(db, owner, me)
    balance = adjusted(card.snapshot) + sum(r.delta for r in rows if r.card == body.card)
    if (
        balance != body.before
        or (
            balance < body.amount
            if isinstance(body, CardRedemption)
            else balance + body.amount > 2147483647
        )
        or any(r.payment == body.payment for r in rows)
    ):
        raise conflict
    cash = body.cash if isinstance(body, CardRedemption) else body.amount
    if cash:
        record_payment(
            body,
            current,
            db,
            me,
            cash,
            "消费实付" if isinstance(body, CardRedemption) else "储值充值",
            conflict,
        )
    elif db.get(Expense, (me, body.payment)):
        raise conflict
    payload["recorded"] = datetime.now(UTC).isoformat()
    db.add(
        Recharge(
            owner=owner,
            operation=body.operation,
            card=body.card,
            payment=body.payment,
            payload=payload,
        )
    )
    db.commit()


def record_payment(body, current, db, me, cash, label, conflict):
    entry = ExpenseInput(
        author=uuid5(body.relation, str(me)),
        relation=body.relation,
        operation=body.payment,
        own_paid=cash,
        peer_paid=0,
        cents=cash,
        label=label,
        beneficiary="self",
        uses=[ExpenseUse(label=label, cents=cash)],
    )
    _, p = lock_relation(entry, current, db)
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise conflict
    original = db.get(Expense, (me, body.payment))
    if body.create:
        if original:
            raise conflict
        add_entry(db, me, p, entry, entry.model_dump(mode="json", by_alias=True))
    else:
        if (
            not original
            or original.relation != body.relation
            or db.get(LessonPack, uuid5(me, str(body.payment)))
        ):
            raise conflict
        paid = ExpenseInput.model_validate(original.payload)
        if (
            paid.cents != cash
            or paid.own_paid != paid.cents
            or db.scalar(
                select(Refund).where(
                    Refund.original_author == me, Refund.original_operation == body.payment
                )
            )
            or any(
                d.payload["same"] and (me, body.payment) in set(d.keys())
                for d in db.scalars(select(Review).where(Review.relation == body.relation))
            )
        ):
            raise conflict


@router.post("", operation_id="openCard", status_code=204)
def save(body: CardOpening, current: Current, db: DB):
    account, _ = lock_self(db, current)
    row = db.get(Opening, (account.account_id, body.card))
    snapshot = body.model_dump(mode="json")
    if row is None:
        db.add(Opening(owner=account.account_id, card=body.card, snapshot=snapshot))
    elif {k: v for k, v in row.snapshot.items() if k != "adjustments"} != snapshot:
        raise HTTPException(409, "card_conflict")
    db.commit()


class CardReference(Model):
    card: UUID


@router.post("/clear-code", operation_id="clearCardCode", status_code=204)
def clear(body: CardReference, current: Current, db: DB):
    account, _ = lock_self(db, current)
    row = db.get(Opening, (account.account_id, body.card))
    if row:
        row.snapshot = row.snapshot | {"barcode": ""}
    db.commit()


class LessonPack(Base):
    __tablename__ = "lesson_packs"
    course: Mapped[UUID] = mapped_column(primary_key=True)
    relation: Mapped[UUID] = mapped_column(
        ForeignKey("partnerships.invitation_id", ondelete="CASCADE")
    )
    data: Mapped[dict] = mapped_column(JSON)


class LessonPurchase(Model):
    operation: UUID
    relation: UUID
    count: int = Field(strict=True, gt=0, le=999)
    cents: int = Field(strict=True, gt=0, le=99999999)


class Attendance(Model):
    course: UUID
    operation: UUID
    slot: str = Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$")

    @field_validator("slot")
    @classmethod
    def valid(cls, value):
        if datetime.strptime(value, "%Y-%m-%d %H:%M") > datetime.now(
            timezone(timedelta(hours=8))
        ).replace(tzinfo=None):
            raise ValueError
        return value


class LessonReminder(Model):
    course: UUID
    enabled: bool = Field(strict=True)


class LessonUndo(Correction):
    course: UUID
    slot: str = Field(max_length=16)


def remaining(d):
    return d["count"] - sum("undo" not in e for e in d["events"].values())


class LessonEvent(Model):
    reason: str = ""
    corrected: str = ""
    before: int = 0
    by_me: bool = False
    slot: str
    recorded: str
    mine: bool
    both: bool


class LessonView(Model):
    own_payment: str = ""
    course: UUID
    relation: UUID
    remaining: int
    count: int
    remind: bool
    events: list[LessonEvent]


class LessonList(Model):
    courses: list[LessonView]


def active_pairs(me):
    p = Partnership
    return select(p).where(
        (p.first_id == me) | (p.second_id == me),
        p.first_stopped.is_(None),
        p.second_stopped.is_(None),
        p.ended_at.is_(None),
    )


@router.get("/lessons", operation_id="lessonList")
def lesson_list(current: Current, db: DB) -> LessonList:
    me = current[2].person_id
    if not adult(db, current[2]):
        return LessonList(courses=[])
    rows = db.scalars(
        select(LessonPack)
        .where(
            LessonPack.relation.in_(active_pairs(me).with_only_columns(Partnership.invitation_id))
        )
        .order_by(LessonPack.course)
    )
    result = []
    for row in rows:
        d = row.data
        events = [
            LessonEvent(
                slot=s,
                reason=e.get("undo", {}).get("reason", ""),
                corrected=e.get("undo", {}).get("time", ""),
                before=e.get("undo", {}).get("before", 0),
                by_me=e.get("undo", {}).get("actor") == str(me),
                recorded=e["recorded"],
                mine=str(me) in e["actors"],
                both=len(e["actors"]) == 2,
            )
            for s, e in sorted(d["events"].items(), reverse=True)
        ]
        result.append(
            LessonView(
                course=row.course,
                relation=row.relation,
                count=d["count"],
                own_payment=d["payment"] if row.course == uuid5(me, d["payment"]) else "",
                remaining=remaining(d),
                remind=d["alerts"].get(str(me), False),
                events=events,
            )
        )
    return LessonList(courses=result)


@router.post("/lessons", operation_id="buyLessons", status_code=204)
def buy_lessons(body: LessonPurchase, current: Current, db: DB):
    _, person = lock_self(db, current)
    me = person.person_id
    if not adult(db, person):
        raise HTTPException(404, "lesson_unavailable")
    course = uuid5(me, str(body.operation))
    if not db.scalar(
        active_pairs(me).where(Partnership.invitation_id == body.relation).with_for_update()
    ):
        raise HTTPException(404, "lesson_unavailable")
    old = db.get(LessonPack, course)
    conflict = HTTPException(409, "lesson_conflict")
    if old:
        if (
            old.relation != body.relation
            or old.data["count"] != body.count
            or old.data["cents"] != body.cents
        ):
            raise conflict
        return
    payment = CardCharge(
        card=course,
        operation=body.operation,
        payment=body.operation,
        relation=body.relation,
        before=0,
        amount=body.cents,
        create=True,
    )
    record_payment(payment, current, db, me, body.cents, "购买课次", conflict)
    db.add(
        LessonPack(
            course=course,
            relation=body.relation,
            data={
                "count": body.count,
                "payment": str(body.operation),
                "cents": body.cents,
                "events": {},
                "requests": {},
                "alerts": {},
            },
        )
    )
    db.commit()


def authorized_pack(db, current, course):
    _, person = lock_self(db, current)
    me = person.person_id
    if not adult(db, person):
        raise HTTPException(404, "lesson_unavailable")
    pair = db.scalar(
        active_pairs(me)
        .join(LessonPack, LessonPack.relation == Partnership.invitation_id)
        .where(LessonPack.course == course)
        .with_for_update()
    )
    if not pair:
        raise HTTPException(404, "lesson_unavailable")
    return db.get(LessonPack, course), str(me)


@router.post("/lessons/use", operation_id="confirmLesson", status_code=204)
def confirm_lesson(body: Attendance, current: Current, db: DB):
    row, actor = authorized_pack(db, current, body.course)
    d = row.data
    if d.get("plans", {}).get(body.slot, {}).get("cancel"):
        raise HTTPException(409, "lesson_conflict")
    requests = d["requests"]
    key = f"{actor}/{body.operation}"
    old = requests.get(key)
    if old and old != body.slot:
        raise HTTPException(409, "lesson_conflict")
    events = d["events"]
    if "undo" in events.get(body.slot, {}):
        raise HTTPException(409, "lesson_conflict")
    if body.slot not in events and remaining(d) <= 0:
        raise HTTPException(409, "lesson_empty")
    event = events.get(body.slot, {"recorded": datetime.now(UTC).isoformat(), "actors": []})
    if actor not in event["actors"]:
        event = event | {"actors": [*event["actors"], actor]}
    row.data = d | {"events": events | {body.slot: event}, "requests": requests | {key: body.slot}}
    db.commit()


@router.post("/lessons/reminder", operation_id="lessonReminder", status_code=204)
def lesson_reminder(body: LessonReminder, current: Current, db: DB):
    row, actor = authorized_pack(db, current, body.course)
    row.data = row.data | {"alerts": row.data["alerts"] | {actor: body.enabled}}
    db.commit()


@router.post("/lessons/undo", operation_id="undoLesson", status_code=204)
def undo_lesson(body: LessonUndo, current: Current, db: DB):
    row, actor = authorized_pack(db, current, body.course)
    d = row.data
    event = d["events"].get(body.slot)
    if not event:
        raise HTTPException(409, "lesson_conflict")
    if "undo" in event:
        return
    undo = {
        "reason": body.reason,
        "actor": actor,
        "time": datetime.now(UTC).isoformat(),
        "before": remaining(d),
    }
    row.data = d | {"events": d["events"] | {body.slot: event | {"undo": undo}}}
    db.commit()


class PersonalSchedule(Base):
    __tablename__ = "personal_schedules"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    data: Mapped[dict] = mapped_column(JSON)


class ScheduleTarget(Model):
    operation: UUID
    course: str = Field(max_length=36)

    @field_validator("course")
    @classmethod
    def canonical(cls, value):
        if value and str(UUID(value)) != value:
            raise ValueError
        return value


class Semester(ScheduleTarget):
    title: str = Field(max_length=32, pattern=r"\S")
    first: str = Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$")
    end: str = Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")


class ScheduleChange(ScheduleTarget):
    slot: str = Field(max_length=16)
    action: Literal["on", "off", "cancel", "attend", "undo"]


class ScheduledSlot(Model):
    course: str
    title: str
    slot: str
    end: str
    state: str
    alert: bool


class SchedulePack(Model):
    course: UUID
    remaining: int


class Timetable(Model):
    packs: list[SchedulePack]
    slots: list[ScheduledSlot]


def plan_state(data, slot):
    event = data.get("events", {}).get(slot)
    if event:
        return "undone" if "undo" in event else "attended"
    return "cancelled" if data["plans"][slot].get("cancel") else "planned"


@router.get("/lessons/schedule", operation_id="timetable")
def timetable(current: Current, db: DB) -> Timetable:
    _, account, person = current
    me = person.person_id
    sources = []
    private = db.get(PersonalSchedule, account.account_id)
    if private:
        sources.append(("", private.data))
    packs = []
    if adult(db, person):
        for row in db.scalars(
            select(LessonPack)
            .where(
                LessonPack.relation.in_(
                    active_pairs(me).with_only_columns(Partnership.invitation_id)
                )
            )
            .order_by(LessonPack.course)
        ):
            packs.append(SchedulePack(course=row.course, remaining=remaining(row.data)))
            sources.append((str(row.course), row.data))
    slots = []
    for course, data in sources:
        for slot, plan in data.get("plans", {}).items():
            state = plan_state(data, slot)
            slots.append(
                ScheduledSlot(
                    course=course,
                    slot=slot,
                    title=plan["title"],
                    end=plan["end"],
                    state=state,
                    alert=state == "planned" and plan.get("alerts", {}).get(str(me), False),
                )
            )
    return Timetable(packs=packs, slots=sorted(slots, key=lambda x: x.slot))


def schedule_target(body, current, db):
    if body.course:
        return authorized_pack(db, current, UUID(body.course))
    account, person = lock_self(db, current)
    row = db.get(PersonalSchedule, account.account_id)
    if not row:
        row = PersonalSchedule(owner=account.account_id, data={})
        db.add(row)
    return row, str(person.person_id)


def replay(row, actor, body):
    key = f"{actor}/{body.operation}"
    requests = row.data.get("plan_requests", {})
    payload = body.model_dump(mode="json")
    if key in requests:
        if requests[key] != payload:
            raise HTTPException(409, "lesson_conflict")
        return True
    row.data = row.data | {"plan_requests": requests | {key: payload}}
    return False


@router.post("/lessons/schedule", operation_id="addSemester", status_code=204)
def add_semester(body: Semester, current: Current, db: DB):
    try:
        first = datetime.strptime(body.first, "%Y-%m-%d %H:%M")
        end = datetime.strptime(body.end, "%Y-%m-%d")
    except ValueError:
        raise HTTPException(422, "invalid_term") from None
    days = (end.date() - first.date()).days
    if not 0 <= days <= 366:
        raise HTTPException(422, "invalid_term")
    row, actor = schedule_target(body, current, db)
    if replay(row, actor, body):
        return
    plans = row.data.get("plans", {}).copy()
    for offset in range(0, days + 1, 7):
        slot = (first + timedelta(days=offset)).isoformat(" ", timespec="minutes")
        if slot in plans or slot in row.data.get("events", {}):
            raise HTTPException(409, "lesson_conflict")
        plans[slot] = {"title": body.title.strip(), "end": body.end}
    row.data = row.data | {"plans": plans}
    db.commit()


@router.post("/lessons/change", operation_id="changeSchedule", status_code=204)
def change_schedule(body: ScheduleChange, current: Current, db: DB):
    row, actor = schedule_target(body, current, db)
    slot = body.slot
    plan = row.data.get("plans", {}).get(slot)
    if not plan:
        raise HTTPException(404, "lesson_unavailable")
    if body.action == "attend" and body.course:
        return confirm_lesson(attendance(body), current, db)
    if replay(row, actor, body):
        return
    state = plan_state(row.data, slot)
    if body.action == "undo" and not body.course and state == "attended":
        row.data = row.data | {"events": row.data["events"] | {slot: {"undo": True}}}
    elif state != "planned":
        raise HTTPException(409, "lesson_conflict")
    elif body.action == "attend":
        attendance(body)
        row.data = row.data | {"events": row.data.get("events", {}) | {slot: {"attended": True}}}
    elif body.action in ("on", "off", "cancel"):
        updated = plan | (
            {"cancel": True}
            if body.action == "cancel"
            else {"alerts": plan.get("alerts", {}) | {actor: body.action == "on"}}
        )
        row.data = row.data | {"plans": row.data["plans"] | {slot: updated}}
    else:
        raise HTTPException(409, "lesson_conflict")
    db.commit()


def attendance(body):
    try:
        return Attendance(
            course=UUID(body.course) if body.course else UUID(int=0),
            slot=body.slot,
            operation=body.operation,
        )
    except ValueError:
        raise HTTPException(422, "future_slot") from None
