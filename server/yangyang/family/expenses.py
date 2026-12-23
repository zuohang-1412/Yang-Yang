from datetime import UTC, datetime
from uuid import UUID, uuid5

from fastapi import APIRouter, HTTPException
from pydantic import Field, model_validator
from sqlalchemy import JSON, ForeignKeyConstraint, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Person
from yangyang.identity.schema import Model, Problem

from .models import Partnership

router = APIRouter(
    prefix="/v1/expenses", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)
MAX = 9999999999


class Expense(Base):
    __tablename__ = "expenses"
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    relation: Mapped[UUID] = mapped_column(index=True)
    peer: Mapped[UUID]
    author_name: Mapped[str]
    peer_name: Mapped[str]
    payload: Mapped[dict] = mapped_column(JSON)


class ExpenseUse(Model):
    label: str = Field(min_length=1, max_length=48, pattern=r"^[^\r\n\x00]+$")
    cents: int = Field(strict=True, gt=0, le=MAX)


class ExpenseInput(ExpenseUse):
    relation: UUID
    operation: UUID
    author: UUID
    own_paid: int = Field(strict=True, ge=0, le=MAX)
    peer_paid: int = Field(strict=True, ge=0, le=MAX)
    beneficiary: str = Field(pattern="^(self|peer|both)$")
    uses: list[ExpenseUse] = Field(min_length=1, max_length=20)

    @model_validator(mode="after")
    def balanced(self):
        if (
            not self.label.strip()
            or any(not u.label.strip() for u in self.uses)
            or self.own_paid + self.peer_paid != self.cents
            or sum(u.cents for u in self.uses) != self.cents
        ):
            raise ValueError("expense_invalid")
        return self


class Refund(Base):
    __tablename__ = "refunds"
    __table_args__ = (
        ForeignKeyConstraint(
            ["original_author", "original_operation"], ["expenses.author", "expenses.operation"]
        ),
    )
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    original_author: Mapped[UUID]
    original_operation: Mapped[UUID]
    payload: Mapped[dict] = mapped_column(JSON)
    recorded: Mapped[str]


class RefundInput(Model):
    author: UUID
    relation: UUID
    operation: UUID
    original_author: UUID
    original_operation: UUID
    cents: int = Field(strict=True, gt=0, le=MAX)


class RefundReceipt(RefundInput):
    recorded: str


class ExpenseBook(Model):
    relation: UUID
    owner: UUID
    name: str
    peer: str
    active: bool
    entries: list[ExpenseInput]
    refunds: list[RefundReceipt]


class ExpenseBooks(Model):
    books: list[ExpenseBook]


@router.get("", operation_id="expenseBooks")
def books(current: Current, db: DB) -> ExpenseBooks:
    me = current[2].person_id
    result = {}
    for p in db.scalars(
        select(Partnership).where((Partnership.first_id == me) | (Partnership.second_id == me))
    ):
        if p.ended_at or p.first_stopped or p.second_stopped:
            continue
        other = p.first_id if p.second_id == me else p.second_id
        result[p.invitation_id] = ExpenseBook(
            relation=p.invitation_id,
            owner=uuid5(p.invitation_id, str(me)),
            name=db.get(Person, me).nickname,
            peer=db.get(Person, other).nickname,
            active=True,
            entries=[],
            refunds=[],
        )
    for r in db.scalars(
        select(Expense)
        .where((Expense.author == me) | (Expense.peer == me))
        .order_by(Expense.operation)
    ):
        if r.relation not in result:
            own = r.author == me
            result[r.relation] = ExpenseBook(
                relation=r.relation,
                owner=uuid5(r.relation, str(me)),
                name=r.author_name if own else r.peer_name,
                peer=r.peer_name if own else r.author_name,
                active=False,
                entries=[],
                refunds=[],
            )
        result[r.relation].entries.append(ExpenseInput.model_validate(r.payload))
    for item in db.scalars(
        select(Refund)
        .join(Expense)
        .where((Expense.author == me) | (Expense.peer == me))
        .order_by(Refund.recorded)
    ):
        receipt = RefundReceipt.model_validate(item.payload | {"recorded": item.recorded})
        if receipt.relation in result:
            result[receipt.relation].refunds.append(receipt)
    return ExpenseBooks(books=list(result.values()))


@router.post("", operation_id="recordExpense")
def record(body: ExpenseInput, current: Current, db: DB) -> ExpenseInput:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Expense, (me, body.operation))
    if old:
        if old.payload != payload:
            raise HTTPException(409, "expense_changed")
        return body
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    peer = p.first_id if p.second_id == me else p.second_id
    db.add(
        Expense(
            author=me,
            peer=peer,
            operation=body.operation,
            relation=body.relation,
            author_name=db.get(Person, me).nickname,
            peer_name=db.get(Person, peer).nickname,
            payload=payload,
        )
    )
    db.commit()
    return body


def lock_relation(body, current, db):
    me = current[2].person_id
    if body.author != uuid5(body.relation, str(me)):
        raise HTTPException(404, "expense_unavailable")
    p = db.scalar(
        select(Partnership)
        .where(
            Partnership.invitation_id == body.relation,
            (Partnership.first_id == me) | (Partnership.second_id == me),
        )
        .with_for_update()
    )
    return me, p


@router.post("/refunds", operation_id="recordRefund")
def refund(body: RefundInput, current: Current, db: DB) -> RefundReceipt:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Refund, (me, body.operation))
    if old:
        if old.payload != payload:
            raise HTTPException(409, "expense_changed")
        return RefundReceipt(**payload, recorded=old.recorded)
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    author = next(
        (
            person
            for person in (p.first_id, p.second_id)
            if uuid5(body.relation, str(person)) == body.original_author
        ),
        None,
    )
    original = db.scalar(
        select(Expense)
        .where(
            Expense.author == author,
            Expense.operation == body.original_operation,
            Expense.relation == body.relation,
        )
        .with_for_update()
    )
    if original is None:
        raise HTTPException(404, "expense_unavailable")
    previous = db.scalars(
        select(Refund).where(
            Refund.original_author == original.author,
            Refund.original_operation == original.operation,
        )
    )
    if sum(r.payload["cents"] for r in previous) + body.cents > original.payload["cents"]:
        raise HTTPException(409, "refund_exceeded")
    recorded = datetime.now(UTC).isoformat()
    db.add(
        Refund(
            author=me,
            operation=body.operation,
            original_author=author,
            original_operation=original.operation,
            payload=payload,
            recorded=recorded,
        )
    )
    db.commit()
    return RefundReceipt(**payload, recorded=recorded)
