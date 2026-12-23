from time import time_ns
from uuid import UUID, uuid4, uuid5

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import JSON, BigInteger, ForeignKey, UniqueConstraint, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .admin import adult
from .expenses import Expense, ExpenseShare, PurchaseReceipt, Review
from .models import Family, Partnership
from .models import Membership as M

router = APIRouter(
    prefix="/v1/assignments", responses={n: {"model": Problem} for n in (401, 404, 422)}
)


class Assignment(Base):
    __tablename__ = "assignments"
    __table_args__ = (
        UniqueConstraint("author", "todo", name="uq_assignment"),
        UniqueConstraint("previous_turn", name="uq_previous_turn"),
    )
    previous_turn: Mapped[UUID | None]
    request_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    author: Mapped[UUID]
    todo: Mapped[UUID]
    sender: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref", ondelete="CASCADE"))
    recipient: Mapped[UUID] = mapped_column(
        ForeignKey("memberships.member_ref", ondelete="CASCADE")
    )
    choices: Mapped[dict] = mapped_column(JSON, server_default="{}")
    purchase: Mapped[dict] = mapped_column(JSON, server_default="{}")
    history: Mapped[list] = mapped_column(JSON, server_default="[]")
    completion_round: Mapped[int] = mapped_column(BigInteger, server_default="1")
    sender_ms: Mapped[int] = mapped_column(BigInteger, server_default="0")
    recipient_ms: Mapped[int] = mapped_column(BigInteger, server_default="0")
    revision: Mapped[int] = mapped_column(BigInteger, server_default="0")
    due_ms: Mapped[int] = mapped_column(BigInteger, server_default="0")
    title: Mapped[str]
    deleted_ms: Mapped[int] = mapped_column(BigInteger, server_default="0")
    accepted: Mapped[bool] = mapped_column(default=False)


class Candidate(Model):
    ref: UUID
    name: str


class SendTodo(Model):
    planned: int = Field(default=0, ge=0, le=99999999, strict=True)
    due_ms: int = Field(default=0, ge=0, le=4134076800000, multiple_of=60000, strict=True)
    todo: UUID
    recipient: UUID
    title: str = Field(min_length=1, max_length=2048, pattern=r"^[^\r\n\x00]+$")


class AcceptTodo(Model):
    revision: int = Field(default=0, ge=0, strict=True)
    request_id: UUID


class ChangeDue(AcceptTodo):
    revision: int = Field(ge=0, strict=True)
    due_ms: int = Field(ge=0, le=4134076800000, multiple_of=60000, strict=True)


class PurchaseMarks(Model):
    sender_count: int = 0
    sender_paid: int = 0
    recipient_count: int = 0
    recipient_paid: int = 0


class PastCompletion(PurchaseMarks):
    revision: int
    sender_operation: str
    recipient_operation: str
    sender_ms: int
    recipient_ms: int
    reopened_by_sender: bool
    reopened_ms: int


class AssignedTodo(AcceptTodo, PurchaseMarks):
    planned: int = 0
    rotated: bool
    has_next: bool
    history: list[PastCompletion]
    sender_operation: str
    recipient_operation: str
    sender_ms: int
    recipient_ms: int
    revision: int
    due_ms: int
    todo: UUID
    title: str
    incoming: bool
    name: str
    accepted: bool


class DeletedTodo(Model):
    deleted_ms: int
    todo: UUID


class TodoBoard(Model):
    deleted: list[DeletedTodo]
    people: list[Candidate]
    items: list[AssignedTodo]


def roster(db, current, lock=False):
    me = current[2].person_id
    homes = select(M.family_id).where(M.person_id == me)
    query = select(M).where(M.family_id.in_(homes)).order_by(M.member_ref)
    rows = db.scalars(query.with_for_update() if lock else query).all()
    own = {m.family_id: m.member_ref for m in rows if m.person_id == me and adult(db, m)}
    pairs = {}
    for m in rows:
        if m.family_id in own and m.person_id != me and adult(db, m):
            link = select(Partnership).where(
                Partnership.first_id == min(me, m.person_id),
                Partnership.second_id == max(me, m.person_id),
            )
            partner = db.scalar(link.with_for_update() if lock else link)
            if partner and (partner.ended_at or partner.first_stopped or partner.second_stopped):
                continue
            family = db.get(Family, m.family_id)
            p = db.get(Person, m.person_id)
            pairs[m.member_ref] = (
                own[m.family_id],
                p.nickname
                + " · "
                + db.get(Account, p.account_id).public_id
                + f" · {family.name}（{str(m.family_id)[:8]}）",
            )
    return pairs


@router.get("", operation_id="todoBoard")
def board(current: Current, db: DB) -> TodoBoard:
    pairs = roster(db, current)
    refs = {v[0] for v in pairs.values()}
    items = []
    rows = db.scalars(
        select(Assignment).where(Assignment.sender.in_(refs) | Assignment.recipient.in_(refs))
    ).all()
    predecessors = {r.previous_turn for r in rows if r.previous_turn}
    for r in rows:
        if r.deleted_ms:
            continue
        incoming = r.recipient in refs
        peer, own = (r.sender, r.recipient) if incoming else (r.recipient, r.sender)
        if peer in pairs and pairs[peer][0] == own:
            items.append(
                AssignedTodo(
                    request_id=r.request_id,
                    **{k: v for k, v in r.purchase.items() if not k.endswith("_local")},
                    rotated=r.previous_turn is not None,
                    has_next=r.request_id in predecessors,
                    history=r.history,
                    todo=r.todo,
                    title=r.title,
                    due_ms=r.due_ms,
                    revision=r.revision,
                    incoming=incoming,
                    name=pairs[peer][1],
                    accepted=r.accepted,
                    sender_operation=str(uuid5(r.request_id, f"{r.completion_round}:{r.sender}"))
                    if r.sender_ms
                    else "",
                    recipient_operation=str(
                        uuid5(r.request_id, f"{r.completion_round}:{r.recipient}")
                    )
                    if r.recipient_ms
                    else "",
                    sender_ms=r.sender_ms,
                    recipient_ms=r.recipient_ms,
                )
            )
    deleted = db.execute(
        select(Assignment.todo, Assignment.deleted_ms).where(
            Assignment.author == current[2].person_id, Assignment.deleted_ms > 0
        )
    )
    return TodoBoard(
        deleted=[DeletedTodo(todo=t, deleted_ms=ms) for t, ms in deleted],
        people=[Candidate(ref=k, name=v[1]) for k, v in pairs.items()],
        items=items,
    )


@router.post("", operation_id="sendTodo")
def send(body: SendTodo, current: Current, db: DB) -> TodoBoard:
    pairs = roster(db, current, True)
    if body.recipient not in pairs or not body.title.strip():
        raise HTTPException(404, "unavailable")
    sender = pairs[body.recipient][0]
    old = db.scalar(
        select(Assignment).where(
            Assignment.todo == body.todo, Assignment.author == current[2].person_id
        )
    )
    if old:
        if (
            old.deleted_ms
            or old.due_ms != body.due_ms
            or old.sender != sender
            or old.recipient != body.recipient
            or old.purchase.get("planned", 0) != body.planned
            or old.title != body.title
        ):
            raise HTTPException(404, "unavailable")
    else:
        db.add(
            Assignment(
                revision=int(body.due_ms != 0),
                author=current[2].person_id,
                sender=sender,
                purchase={"planned": body.planned} if body.planned else {},
                **body.model_dump(exclude={"planned"}),
            )
        )
    db.commit()
    return board(current, db)


@router.post("/rotate", operation_id="rotateTodo")
def rotate(body: AcceptTodo, current: Current, db: DB) -> TodoBoard:
    pairs = roster(db, current, True)
    previous = db.get(Assignment, body.request_id, with_for_update=True)
    if (
        not previous
        or previous.purchase
        or previous.deleted_ms
        or previous.sender not in pairs
        or pairs[previous.sender][0] != previous.recipient
        or not previous.accepted
        or previous.revision != body.revision
        or not (previous.sender_ms or previous.recipient_ms)
    ):
        raise HTTPException(404, "unavailable")
    # One successor per assignment, even after a lost reply or a reopen.
    existing = db.scalar(select(Assignment).where(Assignment.previous_turn == previous.request_id))
    if not existing:
        db.add(
            Assignment(
                previous_turn=previous.request_id,
                author=current[2].person_id,
                sender=previous.recipient,
                recipient=previous.sender,
                todo=uuid4(),
                title=previous.title,
            )
        )
    db.commit()
    return board(current, db)


class JoinPurchase(AcceptTodo):
    local: UUID


@router.post("/purchase/join", operation_id="joinPurchase")
def join_purchase(body: JoinPurchase, current: Current, db: DB) -> TodoBoard:
    pairs = roster(db, current, True)
    row = db.get(Assignment, body.request_id, with_for_update=True)
    if not row or not row.purchase or row.deleted_ms or row.revision != body.revision:
        raise HTTPException(404, "unavailable")
    if row.recipient in pairs and pairs[row.recipient][0] == row.sender:
        key = "sender_local"
    elif row.sender in pairs and pairs[row.sender][0] == row.recipient:
        key = "recipient_local"
        row.accepted = True
    else:
        raise HTTPException(404, "unavailable")
    # The invitation fixes both membership refs and the responsible person.
    # Each participant can attach a local draft without creating another assignment.
    if key not in row.purchase:
        if row.sender_ms or row.recipient_ms:
            raise HTTPException(409, "changed")
        row.purchase = {**row.purchase, key: str(body.local)}
    db.commit()
    return board(current, db)


@router.post("/accept", operation_id="acceptTodo")
def accept(body: AcceptTodo, current: Current, db: DB) -> TodoBoard:
    pairs = roster(db, current, True)
    row = db.get(Assignment, body.request_id)
    if (
        not row
        or row.deleted_ms
        or row.sender not in pairs
        or pairs[row.sender][0] != row.recipient
    ):
        raise HTTPException(404, "unavailable")
    if row.revision != body.revision:
        raise HTTPException(404, "unavailable")
    row.accepted = True
    db.commit()
    return board(current, db)


class EditTodo(AcceptTodo):
    revision: int = Field(ge=0, strict=True)
    title: str = Field(min_length=1, max_length=2048, pattern=r"^[^\x00-\x1f\x7f\u2028\u2029]+$")


@router.post("/edit", operation_id="editTodo")
def edit(body: EditTodo, current: Current, db: DB) -> TodoBoard:
    return update_content(body, current, db)


@router.post("/due", operation_id="changeDue")
def change_due(body: ChangeDue, current: Current, db: DB) -> TodoBoard:
    return update_content(body, current, db)


class TrashTodo(AcceptTodo):
    revision: int = Field(ge=0, strict=True)
    accepted: bool = Field(strict=True)
    sender_ms: int = Field(ge=0, strict=True)
    recipient_ms: int = Field(ge=0, strict=True)


@router.post("/trash", operation_id="trashTodo")
def trash(body: TrashTodo, current: Current, db: DB) -> TodoBoard:
    return update_content(body, current, db)


def update_content(body, current, db):
    pairs = roster(db, current, True)
    row = db.get(Assignment, body.request_id, with_for_update=True)
    if (
        not row
        or (row.purchase and isinstance(body, EditTodo))
        or (row.deleted_ms and not isinstance(body, TrashTodo))
        or row.recipient not in pairs
        or pairs[row.recipient][0] != row.sender
        or (isinstance(body, EditTodo) and not row.accepted)
        or (isinstance(body, ChangeDue) and (row.sender_ms or row.recipient_ms))
        or row.author != current[2].person_id
        or row.revision != body.revision + int(bool(row.deleted_ms))
    ):
        raise HTTPException(404, "unavailable")
    if isinstance(body, TrashTodo):
        if (row.accepted, row.sender_ms, row.recipient_ms) != (
            body.accepted,
            body.sender_ms,
            body.recipient_ms,
        ):
            raise HTTPException(404, "unavailable")
        if row.deleted_ms:
            return board(current, db)
        if receipts(db, row):
            raise HTTPException(409, "received")
        # Recovery uses the encrypted local original. Keep only replay checks here.
        row.title = ""
        row.due_ms = 0
        row.history = []
        row.deleted_ms = time_ns() // 1000000
    elif isinstance(body, ChangeDue):
        row.due_ms = body.due_ms
    else:
        if not body.title.strip(" \u200b\u200c\u200d\u200e\u200f\ufeff").strip():
            raise HTTPException(422, "empty")
        row.title = body.title.strip()
    row.revision += 1
    db.commit()
    return board(current, db)


class CompleteTodo(AcceptTodo):
    count: int = Field(default=0, ge=0, le=99999999, strict=True)
    # Zero means undisclosed. Positive values encode cents plus one.
    paid: int = Field(default=0, ge=0, le=100000000000, strict=True)
    operated_ms: int = Field(default=0, ge=0, le=4102444800000, strict=True)
    seen_sender_ms: int = Field(default=0, ge=0, strict=True)
    seen_recipient_ms: int = Field(default=0, ge=0, strict=True)
    revision: int = Field(ge=0, strict=True)


@router.post("/complete", operation_id="completeTodo")
def complete(body: CompleteTodo, current: Current, db: DB) -> TodoBoard:
    return transition(body, current, db, False)


@router.post("/reopen", operation_id="reopenTodo")
def reopen(body: CompleteTodo, current: Current, db: DB) -> TodoBoard:
    return transition(body, current, db, True)


def transition(body, current, db, undo):
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    pairs = roster(db, current, True)
    row = db.get(Assignment, body.request_id, with_for_update=True)
    if not row or row.deleted_ms or not row.accepted:
        raise HTTPException(404, "unavailable")
    # Each participant has one immutable mark in this round.
    if (
        row.recipient in pairs
        and pairs[row.recipient][0] == row.sender
        and row.author == current[2].person_id
    ):
        sender = True
    elif row.sender in pairs and pairs[row.sender][0] == row.recipient:
        sender = False
    else:
        raise HTTPException(404, "unavailable")
    if row.revision != body.revision:
        if undo and any(
            h["revision"] == body.revision and h["reopened_by_sender"] == sender
            for h in row.history
        ):
            return board(current, db)
        raise HTTPException(404, "unavailable")
    if (
        row.purchase
        and (undo or not (row.sender_ms if sender else row.recipient_ms))
        and receipts(db, row)
    ):
        raise HTTPException(409, "received")
    if row.purchase and not undo:
        if not body.operated_ms or not body.count:
            raise HTTPException(422, "purchase")
        side = "sender" if sender else "recipient"
        marks = {f"{side}_count": body.count, f"{side}_paid": body.paid}
        if row.sender_ms if sender else row.recipient_ms:
            if any(row.purchase.get(k) != v for k, v in marks.items()):
                raise HTTPException(409, "changed")
        else:
            row.purchase = {**row.purchase, **marks}
    elif body.count or body.paid:
        raise HTTPException(422, "purchase")
    now = body.operated_ms or time_ns() // 1000000
    if undo:
        if (
            not {"seen_sender_ms", "seen_recipient_ms"}.issubset(body.model_fields_set)
            or not body.operated_ms
            or (body.seen_sender_ms, body.seen_recipient_ms)
            != (
                row.sender_ms,
                row.recipient_ms,
            )
        ):
            raise HTTPException(409, "changed")
        if not (row.sender_ms or row.recipient_ms):
            raise HTTPException(404, "unavailable")
        row.history = [
            *row.history,
            {
                **{k: v for k, v in row.purchase.items() if k.endswith(("_count", "_paid"))},
                "revision": row.revision,
                "sender_operation": str(
                    uuid5(row.request_id, f"{row.completion_round}:{row.sender}")
                )
                if row.sender_ms
                else "",
                "recipient_operation": str(
                    uuid5(row.request_id, f"{row.completion_round}:{row.recipient}")
                )
                if row.recipient_ms
                else "",
                "sender_ms": row.sender_ms,
                "recipient_ms": row.recipient_ms,
                "reopened_by_sender": sender,
                "reopened_ms": now,
            },
        ]
        if row.purchase:
            row.purchase = {
                k: v for k, v in row.purchase.items() if k == "planned" or k.endswith("_local")
            }
        row.sender_ms = row.recipient_ms = 0
        row.revision += 1
        row.completion_round += 1
    elif sender:
        row.sender_ms = row.sender_ms or now
    else:
        row.recipient_ms = row.recipient_ms or now
    db.commit()
    return board(current, db)


class BillChoice(Model):
    bill: UUID
    reference: UUID
    label: str
    cents: int
    blocked: bool


class ReceiptOptions(Model):
    choices: list[BillChoice]
    linked: list[BillChoice]
    status: str
    taken: str


class ReceivePurchase(AcceptTodo):
    sender_ms: int
    recipient_ms: int
    bill: UUID
    intent: UUID
    side: str = Field(pattern="^(sender|recipient)$")
    split: bool = Field(strict=True)
    applied: bool = Field(strict=True)


def receipts(db, row):
    return db.scalars(
        select(PurchaseReceipt).where(PurchaseReceipt.request_id == row.request_id)
    ).all()


def purchase_access(body, current, db):
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    pairs = roster(db, current, True)
    row = db.get(Assignment, body.request_id, with_for_update=True)
    if (
        not row
        or row.deleted_ms
        or not row.accepted
        or not row.purchase
        or row.revision != body.revision
        or not (row.sender_ms or row.recipient_ms)
    ):
        raise HTTPException(404, "unavailable")
    for peer, own in [(row.sender, row.recipient), (row.recipient, row.sender)]:
        if peer in pairs and pairs[peer][0] == own:
            return row, db.scalar(select(M).where(M.member_ref == own))
    raise HTTPException(404, "unavailable")


def visible_bills(db, member):
    # Serialize with sharing, duplicate decisions and other receipt entrances.
    result = {}
    for p in db.scalars(
        select(Partnership)
        .where(
            Partnership.family_id == member.family_id,
            Partnership.ended_at.is_(None),
            Partnership.first_stopped.is_(None),
            Partnership.second_stopped.is_(None),
        )
        .order_by(Partnership.invitation_id)
        .with_for_update()
    ):
        rows = db.scalars(select(Expense).where(Expense.relation == p.invitation_id)).all()
        reviews = db.scalars(select(Review).where(Review.relation == p.invitation_id)).all()
        linked = {key: d.keys() for d in reviews if d.payload["same"] for key in list(d.keys())}
        checked = [d.keys() for d in reviews]
        for e in rows:
            key = e.author, e.operation
            full = member.person_id in (e.author, e.peer)
            share = None if full else db.get(ExpenseShare, (*key, member.member_ref))
            if not full and not (share and share.version % 2):
                continue
            bill = uuid5(member.member_ref, f"{e.author}:{e.operation}")
            label = e.author_name + (" · " + e.payload["label"] if full else " · 代购")
            blocked = any(
                o.author != e.author
                and o.payload["cents"] == e.payload["cents"]
                and o.payload["label"].strip() == e.payload["label"].strip()
                and {key, (o.author, o.operation)} not in checked
                and key not in linked
                and (o.author, o.operation) not in linked
                for o in rows
            )
            # Never project a private comparison or its reason to a guest.
            if blocked and not full:
                continue
            result[bill] = (
                key,
                linked.get(key, {key}),
                BillChoice(
                    bill=bill,
                    reference=e.operation if full else bill,
                    label=label,
                    cents=e.payload["cents"],
                    blocked=blocked,
                ),
            )
    return result


@router.post("/purchase/options", operation_id="receiptOptions")
def options(body: AcceptTodo, current: Current, db: DB) -> ReceiptOptions:
    row, member = purchase_access(body, current, db)
    visible = visible_bills(db, member)
    choices = [
        choice
        for _, keys, choice in visible.values()
        if not any(db.get(PurchaseReceipt, k) for k in keys)
    ]
    taken = receipts(db, row)
    status = "待收货"
    if taken:
        status = (
            "采购完成"
            if all(r.applied for r in taken) and len(taken) == 1 + int(taken[0].split)
            else "收货处理中"
        )
    linked = [
        choice
        for key, _, choice in visible.values()
        if any((r.author, r.operation) == key for r in taken)
    ]
    sides = {r.side for r in taken}
    if taken and not taken[0].split:
        sides = {"sender", "recipient"}
    return ReceiptOptions(
        choices=choices, linked=linked, status=status, taken=",".join(sorted(sides))
    )


@router.post("/purchase/receive", operation_id="receivePurchase")
def receive(body: ReceivePurchase, current: Current, db: DB) -> ReceivePurchase:
    row, member = purchase_access(body, current, db)
    entry = visible_bills(db, member).get(body.bill)
    if not entry:
        # Distinguish an uncommitted stale selection from a reserved, now
        # revoked one. Never release a reservation after a lost acknowledgement.
        if not any(
            r.intent == body.intent and r.receiver == member.person_id for r in receipts(db, row)
        ):
            raise HTTPException(409, "check_receipt")
        raise HTTPException(404, "unavailable")
    key, keys, choice = entry
    mark = row.purchase.get(body.side + "_paid", 0)
    if (
        (row.sender_ms, row.recipient_ms) != (body.sender_ms, body.recipient_ms)
        or not getattr(row, body.side + "_ms")
        or (body.split and not (row.sender_ms and row.recipient_ms))
        or (mark and mark != choice.cents + 1)
    ):
        raise HTTPException(409, "check_marks")
    old = db.get(PurchaseReceipt, key)
    if old:
        if (old.request_id, old.intent, old.receiver, old.side, old.split) != (
            row.request_id,
            body.intent,
            member.person_id,
            body.side,
            body.split,
        ):
            raise HTTPException(409, "received")
        if body.applied:
            old.applied = True
    else:
        if (
            body.applied
            or choice.blocked
            or any(db.get(PurchaseReceipt, k) for k in keys)
            or any(not body.split or not r.split or r.side == body.side for r in receipts(db, row))
        ):
            raise HTTPException(409, "check_receipt")
        db.add(
            PurchaseReceipt(
                author=key[0],
                operation=key[1],
                request_id=row.request_id,
                intent=body.intent,
                receiver=member.person_id,
                side=body.side,
                split=body.split,
                applied=False,
            )
        )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise HTTPException(409, "check_receipt") from exc
    return body
