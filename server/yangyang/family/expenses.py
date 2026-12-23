from datetime import UTC, datetime
from uuid import UUID, uuid4, uuid5

from fastapi import APIRouter, HTTPException
from pydantic import Field, model_validator
from sqlalchemy import JSON, ForeignKeyConstraint, UniqueConstraint, select, tuple_
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import Membership, Partnership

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
    month: int = Field(default=0, strict=True)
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
            (self.month != 0 and not valid_month(self.month))
            or not self.label.strip()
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


class Review(Base):
    __tablename__ = "expense_reviews"
    __table_args__ = (
        ForeignKeyConstraint(["author", "mine"], ["expenses.author", "expenses.operation"]),
        ForeignKeyConstraint(["peer", "other"], ["expenses.author", "expenses.operation"]),
    )
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    peer: Mapped[UUID]
    mine: Mapped[UUID]
    other: Mapped[UUID]
    relation: Mapped[UUID] = mapped_column(index=True)
    payload: Mapped[dict] = mapped_column(JSON)

    def keys(self):
        return {(self.author, self.mine), (self.peer, self.other)}


class ReviewInput(Model):
    author: UUID
    operation: UUID
    relation: UUID
    mine: UUID
    peer: UUID
    same: bool = Field(strict=True)
    mine_refunded: int = Field(strict=True, ge=0, le=MAX)
    peer_refunded: int = Field(strict=True, ge=0, le=MAX)


class Split(Base):
    __tablename__ = "expense_splits"
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    relation: Mapped[UUID] = mapped_column(index=True)
    payload: Mapped[dict] = mapped_column(JSON)


class SplitInput(Model):
    author: UUID
    operation: UUID
    relation: UUID
    original_author: UUID
    original_operation: UUID
    linked: bool = Field(strict=True)
    net: int = Field(strict=True, ge=0, le=MAX)
    # All amounts follow the original recorder's perspective.
    own_returned: int = Field(strict=True, ge=0, le=MAX)
    mode: str = Field(pattern="^(amount|ratio|units)$")
    first: int = Field(strict=True, ge=0, le=MAX)
    second: int = Field(strict=True, ge=0, le=MAX)
    tail_first: bool = Field(strict=True)
    first_share: int = Field(strict=True, ge=0, le=MAX)
    second_share: int = Field(strict=True, ge=0, le=MAX)

    @model_validator(mode="after")
    def balanced(self):
        a, b = self.first, self.second
        if self.mode != "amount":
            if not 0 < a + b <= 1000000:
                raise ValueError("weights")
            a, b = self.net * a // (a + b), self.net * b // (a + b)
            if self.tail_first:
                a = self.net - b
            else:
                b = self.net - a
        if a + b != self.net or (a, b) != (self.first_share, self.second_share):
            raise ValueError("unbalanced")
        return self

    def snapshot(self):
        return self.original_author, self.original_operation, self.linked, self.net


class Settlement(Base):
    __tablename__ = "expense_settlements"
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    relation: Mapped[UUID] = mapped_column(index=True)
    payload: Mapped[dict] = mapped_column(JSON)


class SettlementInput(Model):
    author: UUID
    operation: UUID
    relation: UUID
    split_author: UUID
    split_operation: UUID
    paying: bool = Field(strict=True)
    cents: int = Field(strict=True, gt=0, le=MAX * 4)


class ExpenseBook(Model):
    settlements: list[SettlementInput]
    splits: list[SplitInput]
    relation: UUID
    owner: UUID
    name: str
    peer: str
    active: bool
    entries: list[ExpenseInput]
    reviews: list[ReviewInput]
    refunds: list[RefundReceipt]


class ExpenseShare(Base):
    __tablename__ = "expense_shares"
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    member: Mapped[UUID] = mapped_column(primary_key=True, index=True)
    # Odd revisions grant access. Keep even revisions to reject delayed grants.
    version: Mapped[int]
    __table_args__ = (
        ForeignKeyConstraint(["author", "operation"], ["expenses.author", "expenses.operation"]),
    )


class ShareExpense(Model):
    relation: UUID
    author: UUID
    operation: UUID
    member: UUID
    version: int = Field(strict=True, gt=0, le=2147483647)


class ExpenseRecipient(Model):
    yangyang_id: str
    relation: UUID
    member: UUID
    nickname: str


class SharedPurchase(Model):
    receipt: UUID
    sender: str
    cents: int


def recipients(p):
    return (
        select(Membership, Person.nickname, Account.public_id)
        .select_from(Membership)
        .join(Person)
        .join(Account, Person.account_id == Account.account_id)
        .where(
            Membership.family_id == p.family_id,
            Membership.person_id.not_in([p.first_id, p.second_id]),
            Person.account_id.is_not(None),
        )
    )


@router.post("/share", operation_id="shareExpense")
def share_expense(body: ShareExpense, current: Current, db: DB) -> ShareExpense:
    # Match receipt lock order: membership before partnership.
    db.scalar(select(Membership).where(Membership.member_ref == body.member).with_for_update())
    me, p = lock_relation(body, current, db)
    row = db.get(Expense, (me, body.operation))
    if (
        not p
        or p.ended_at
        or p.first_stopped
        or p.second_stopped
        or not row
        or row.relation != body.relation
        or not db.scalar(
            recipients(p).where(Membership.member_ref == body.member).with_for_update(of=Membership)
        )
    ):
        raise HTTPException(404, "expense_unavailable")
    old = db.get(ExpenseShare, (me, body.operation, body.member))
    version = old.version if old else 0
    if body.version == version:
        return body
    if body.version != version + 1:
        raise HTTPException(409, "expense_changed")
    if not old:
        old = ExpenseShare(author=me, operation=body.operation, member=body.member)
        db.add(old)
    old.version = body.version
    db.commit()
    return body


def received_purchases(db, me):
    return [
        SharedPurchase(
            receipt=uuid5(s.member, f"{s.author}:{s.operation}"),
            sender=r.author_name,
            cents=r.payload["cents"],
        )
        for s, r in db.execute(
            select(ExpenseShare, Expense)
            .join(Expense)
            .join(Partnership, Partnership.invitation_id == Expense.relation)
            .join(Membership, Membership.member_ref == ExpenseShare.member)
            .where(
                Membership.person_id == me,
                Membership.family_id == Partnership.family_id,
                Partnership.ended_at.is_(None),
                Partnership.first_stopped.is_(None),
                Partnership.second_stopped.is_(None),
                ExpenseShare.version % 2 == 1,
            )
        )
    ]


class PurchaseInbox(Model):
    received: list[SharedPurchase]


@router.get("/received", operation_id="purchaseInbox")
def purchase_inbox(current: Current, db: DB) -> PurchaseInbox:
    return PurchaseInbox(received=received_purchases(db, current[2].person_id))


class ExpenseBooks(Model):
    recipients: list[ExpenseRecipient]
    shares: list[ShareExpense]
    received: list[SharedPurchase]
    books: list[ExpenseBook]


@router.get("", operation_id="expenseBooks")
def books(current: Current, db: DB) -> ExpenseBooks:
    me = current[2].person_id
    result = {}
    targets = []
    for p in db.scalars(
        select(Partnership).where((Partnership.first_id == me) | (Partnership.second_id == me))
    ):
        if p.ended_at or p.first_stopped or p.second_stopped:
            continue
        targets.extend(
            ExpenseRecipient(
                relation=p.invitation_id, member=m.member_ref, nickname=n, yangyang_id=pid
            )
            for m, n, pid in db.execute(recipients(p))
        )
        other = p.first_id if p.second_id == me else p.second_id
        result[p.invitation_id] = ExpenseBook(
            relation=p.invitation_id,
            owner=uuid5(p.invitation_id, str(me)),
            name=db.get(Person, me).nickname,
            peer=db.get(Person, other).nickname,
            active=True,
            entries=[],
            settlements=[],
            splits=[],
            refunds=[],
            reviews=[],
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
                settlements=[],
                splits=[],
                refunds=[],
                reviews=[],
            )
        result[r.relation].entries.append(ExpenseInput.model_validate(r.payload))
    for decision in db.scalars(select(Review).where((Review.author == me) | (Review.peer == me))):
        if decision.relation in result:
            result[decision.relation].reviews.append(ReviewInput.model_validate(decision.payload))
    for item in db.scalars(
        select(Refund)
        .join(Expense)
        .where((Expense.author == me) | (Expense.peer == me))
        .order_by(Refund.recorded)
    ):
        receipt = RefundReceipt.model_validate(item.payload | {"recorded": item.recorded})
        if receipt.relation in result:
            result[receipt.relation].refunds.append(receipt)
    for receipt in db.scalars(select(Settlement).where(Settlement.relation.in_(result.keys()))):
        result[receipt.relation].settlements.append(SettlementInput.model_validate(receipt.payload))
    for split in db.scalars(select(Split).where(Split.relation.in_(result.keys()))):
        result[split.relation].splits.append(SplitInput.model_validate(split.payload))
    # 归月只改变展示与预算投影，原请求保留，旧设备补交仍可按原文核对。
    dates = {
        (
            event.relation,
            UUID(event.payload["creator"]),
            UUID(event.payload["target"]),
        ): event.payload["month"]
        for event in db.scalars(
            select(BudgetEvent).where(
                BudgetEvent.relation.in_(result.keys()),
                BudgetEvent.payload["action"].as_string() == "date",
            )
        )
    }
    for book in result.values():
        for row in book.entries:
            if not row.month:
                row.month = dates.get((row.relation, row.author, row.operation), 0)
    active = {(t.relation, t.member) for t in targets}
    shares = [
        ShareExpense(
            relation=r.relation,
            author=uuid5(r.relation, str(me)),
            operation=s.operation,
            member=s.member,
            version=s.version,
        )
        for s, r in db.execute(
            select(ExpenseShare, Expense).join(Expense).where(ExpenseShare.author == me)
        )
        if (r.relation, s.member) in active
    ]
    return ExpenseBooks(
        books=list(result.values()),
        recipients=targets,
        shares=shares,
        received=received_purchases(db, me),
    )


@router.post("", operation_id="recordExpense")
def record(body: ExpenseInput, current: Current, db: DB) -> ExpenseInput:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Expense, (me, body.operation))
    if old:
        if {"month": 0, **old.payload} != payload:
            raise HTTPException(409, "expense_changed")
        return body
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    add_entry(db, me, p, body, payload)
    db.commit()
    return body


def add_entry(db, me, p, body, payload):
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
    keys = {(original.author, original.operation)}
    for decision in db.scalars(select(Review).where(Review.relation == body.relation)):
        if decision.payload["same"] and keys & decision.keys():
            keys = decision.keys()
            break
    if refunded(db, keys) + body.cents > original.payload["cents"]:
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


def refunded(db, keys):
    return sum(
        row.payload["cents"]
        for row in db.scalars(
            select(Refund).where(
                tuple_(Refund.original_author, Refund.original_operation).in_(keys)
            )
        )
    )


@router.post("/reviews", operation_id="recordReview")
def review(body: ReviewInput, current: Current, db: DB) -> ReviewInput:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Review, (me, body.operation))
    if old:
        if old.payload != payload:
            raise HTTPException(409, "expense_changed")
        return body
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    peer = p.first_id if p.second_id == me else p.second_id
    mine, other = (me, body.mine), (peer, body.peer)
    a, b = db.get(Expense, mine), db.get(Expense, other)
    if not a or not b or a.relation != body.relation or b.relation != body.relation:
        raise HTTPException(404, "expense_unavailable")
    if (
        a.payload["cents"] != b.payload["cents"]
        or a.payload["label"].strip() != b.payload["label"].strip()
    ):
        raise HTTPException(409, "expense_changed")
    for item in db.scalars(select(Review).where(Review.relation == body.relation)):
        overlap = item.keys() & {mine, other}
        if len(overlap) == 2 or (overlap and item.payload["same"]):
            raise HTTPException(409, "expense_changed")
    if (refunded(db, [mine]), refunded(db, [other])) != (body.mine_refunded, body.peer_refunded):
        raise HTTPException(409, "expense_changed")
    if body.same and all(db.get(PurchaseReceipt, k) for k in (mine, other)):
        raise HTTPException(409, "already_received")
    if body.same and body.mine_refunded + body.peer_refunded > a.payload["cents"]:
        raise HTTPException(409, "refund_exceeded")
    db.add(
        Review(
            author=me,
            operation=body.operation,
            peer=peer,
            mine=body.mine,
            other=body.peer,
            relation=body.relation,
            payload=payload,
        )
    )
    db.commit()
    return body


@router.post("/splits", operation_id="recordSplit")
def split_expense(body: SplitInput, current: Current, db: DB) -> SplitInput:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Split, (me, body.operation))
    if old:
        if old.payload != payload:
            raise HTTPException(409, "expense_changed")
        return body
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    _, keys = validate_snapshot(db, p, body)
    splits = relation_splits(db, body.relation)
    if body.net == 0 and not transfer_adjustment(db, splits, body, keys):
        raise HTTPException(409, "expense_changed")
    for item in splits.values():
        if item.snapshot() == body.snapshot():
            raise HTTPException(409, "expense_changed")
    db.add(Split(author=me, operation=body.operation, relation=body.relation, payload=payload))
    db.commit()
    return body


def validate_snapshot(db, p, body):
    author = next(
        (
            x
            for x in (p.first_id, p.second_id)
            if uuid5(body.relation, str(x)) == body.original_author
        ),
        None,
    )
    key = (author, body.original_operation)
    row = db.get(Expense, key) if author else None
    if not row or row.relation != body.relation:
        raise HTTPException(404, "expense_unavailable")
    keys = {key}
    for decision in db.scalars(select(Review).where(Review.relation == body.relation)):
        if decision.payload["same"] and keys & decision.keys():
            if key != (decision.author, decision.mine):
                raise HTTPException(409, "expense_changed")
            keys = decision.keys()
            break
    original = ExpenseInput.model_validate(row.payload)
    returned = refunded(db, keys)
    if (
        body.linked != (len(keys) == 2)
        or body.net != original.cents - returned
        or body.own_returned > original.own_paid
        or not 0 <= returned - body.own_returned <= original.peer_paid
    ):
        raise HTTPException(409, "expense_changed")
    return original, {(uuid5(body.relation, str(person)), op) for person, op in keys}


def relation_splits(db, relation):
    splits = {}
    for row in db.scalars(select(Split).where(Split.relation == relation)):
        d = SplitInput.model_validate(row.payload)
        splits[d.author, d.operation] = d
    return splits


def transfer_adjustment(db, splits, d, keys, actor=None):
    target = d.author, d.operation
    due = 0
    confirmations = {}
    for receipt in db.scalars(select(Settlement).where(Settlement.relation == d.relation)):
        r = SettlementInput.model_validate(receipt.payload)
        key = r.split_author, r.split_operation
        if key == target and r.author == actor:
            raise HTTPException(409, "expense_changed")
        confirmations.setdefault(key, []).append(r)
    # Count each completed transfer once, in the current original author's direction.
    for key, pair in confirmations.items():
        prior = splits[key]
        if len(pair) == 2 and (prior.original_author, prior.original_operation) in keys:
            payer = next(r for r in pair if r.paying)
            due += payer.cents if payer.author == d.original_author else -payer.cents
    return due


@router.post("/settlements", operation_id="recordSettlement")
def settle(body: SettlementInput, current: Current, db: DB) -> SettlementInput:
    me, p = lock_relation(body, current, db)
    payload = body.model_dump(mode="json", by_alias=True)
    old = db.get(Settlement, (me, body.operation))
    if old:
        if old.payload != payload:
            raise HTTPException(409, "expense_changed")
        return body
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    splits = relation_splits(db, body.relation)
    target = body.split_author, body.split_operation
    if target not in splits:
        raise HTTPException(404, "expense_unavailable")
    d = splits[target]
    original, keys = validate_snapshot(db, p, d)
    due = original.own_paid - d.own_returned - d.first_share
    due += transfer_adjustment(db, splits, d, keys, body.author)
    if body.cents != abs(due) or body.paying != ((due < 0) == (body.author == d.original_author)):
        raise HTTPException(409, "expense_changed")
    db.add(Settlement(author=me, operation=body.operation, relation=body.relation, payload=payload))
    db.commit()
    return body


def valid_month(month):
    return 190001 <= month <= 999912 and 1 <= month % 100 <= 12


class BudgetEvent(Base):
    __tablename__ = "budget_events"
    __table_args__ = (UniqueConstraint("author", "operation"),)
    id: Mapped[int] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    operation: Mapped[UUID]
    relation: Mapped[UUID] = mapped_column(index=True)
    payload: Mapped[dict] = mapped_column(JSON)


class BudgetAction(Model):
    author: UUID
    relation: UUID
    operation: UUID
    month: int = Field(strict=True)
    category: str = Field(min_length=1, max_length=48, pattern=r"^[^\r\n\x00]+$")
    action: str = Field(
        pattern="^(view|ack|wish|received|limit|threshold|reserve|cancel|paid|date|transfer)$"
    )
    label: str = Field(max_length=48, pattern=r"^[^\r\n\x00]*$")
    cents: int = Field(strict=True, ge=0, le=MAX)
    target: UUID
    creator: UUID


class BudgetView(Model):
    needs_date: bool
    configured: bool
    family_limit: int
    limit: int
    threshold: int
    spent: int
    reserved: int
    available: int
    alert: bool
    deliveries: list[BudgetAction]
    plans: list[BudgetAction]
    undated: list[ExpenseInput]


def category_total(book, month, category):
    # 同笔使用核对发起方的用途，缺月时采用另一单已核实月份。
    rows = {(r.author, r.operation): r for r in book.entries}
    links = {
        (d.author, d.mine): next(k for k in rows if k[0] != d.author and k[1] == d.peer)
        for d in book.reviews
        if d.same
    }
    refunds = {}
    for f in book.refunds:
        key = f.original_author, f.original_operation
        refunds[key] = refunds.get(key, 0) + f.cents
    spent = 0
    needs_date = False
    undated = []
    duplicates = set(links.values())
    for key, row in rows.items():
        if key in duplicates:
            continue
        other = links.get(key)
        period = row.month
        if not period and other:
            period = rows[other].month
        if not period:
            undated.append(row)
        if not period or period == month:
            net = row.cents - refunds.get(key, 0) - refunds.get(other, 0)
            # 按累计占比取整，保证各项退款后合计精确到分。
            subtotal = 0
            for use in row.uses:
                end = subtotal + use.cents
                if use.label.strip() == category:
                    share = end * net // row.cents - subtotal * net // row.cents
                    if period:
                        spent += share
                    elif share > 0:
                        needs_date = True
                subtotal = end
    return spent, undated, needs_date


@router.post("/budget", operation_id="categoryBudget")
def budget(body: BudgetAction, current: Current, db: DB) -> BudgetView:
    me, p = lock_relation(body, current, db)
    if not p or p.ended_at or p.first_stopped or p.second_stopped:
        raise HTTPException(404, "expense_unavailable")
    if (
        not valid_month(body.month)
        or (
            body.action == "transfer"
            and (
                not body.cents
                or not body.label
                or body.label != body.label.strip()
                or body.label == body.category
                or body.target != body.relation
                or body.creator != body.author
            )
        )
        or (body.action == "wish" and body.cents != 0)
        or not body.category.strip()
        or body.category.strip() != body.category
        or (body.action in ("reserve", "wish") and not body.label.strip())
        or (body.action in ("reserve", "paid", "limit") and not body.cents)
    ):
        raise HTTPException(422, "invalid_input")
    payload = body.model_dump(mode="json", by_alias=True)
    events = list(
        db.scalars(
            select(BudgetEvent)
            .where(BudgetEvent.relation == body.relation)
            .order_by(BudgetEvent.id)
        )
    )
    limits = {}
    threshold = 0
    alerted = acknowledged = False
    deliveries = {}
    plans = {}
    for event in events:
        data = event.payload
        if data["month"] != body.month:
            continue
        source = data["category"]
        if data["action"] == "limit":
            limits[source] = data["cents"]
        elif data["action"] == "transfer":
            limits[source] -= data["cents"]
            limits[data["label"]] = limits.get(data["label"], 0) + data["cents"]
        if source != body.category:
            continue
        match data["action"]:
            case "threshold" if event.author == me:
                threshold = data["cents"]
            case "alert" if event.author == me:
                alerted = True
            case "ack" if event.author == me:
                acknowledged = True
            case "received":
                deliveries.pop((UUID(data["creator"]), UUID(data["target"])))
            case "wish" | "reserve":
                if data["target"] != data["relation"]:
                    plans.pop((UUID(data["creator"]), UUID(data["target"])))
                plans[UUID(data["author"]), event.operation] = BudgetAction.model_validate(data)
            case "cancel" | "paid":
                original = plans.pop((UUID(data["creator"]), UUID(data["target"])))
                if data["action"] == "paid":
                    deliveries[original.author, original.operation] = original

    book = next(b for b in books(current, db).books if b.relation == body.relation)
    spent, undated, needs_date = category_total(book, body.month, body.category)
    old = db.scalar(
        select(BudgetEvent).where(BudgetEvent.author == me, BudgetEvent.operation == body.operation)
    )
    if old and old.payload != payload:
        raise HTTPException(409, "expense_changed")
    if not old and body.action != "view":
        key = body.creator, body.target
        match body.action:
            case "limit":
                limits[body.category] = body.cents
            case "transfer":
                available = (
                    limits.get(body.category, 0) - spent - sum(p.cents for p in plans.values())
                )
                destination = limits.get(body.label, 0) + body.cents
                if needs_date or body.cents > available or destination > MAX:
                    raise HTTPException(409, "expense_changed")
                limits[body.category] -= body.cents
                limits[body.label] = destination
            case "threshold":
                threshold = body.cents
            case "ack":
                if not alerted:
                    raise HTTPException(409, "expense_changed")
                acknowledged = True
            case "received":
                if not deliveries.pop(key, None):
                    raise HTTPException(409, "expense_changed")
            case "wish" | "reserve":
                if body.target != body.relation:
                    wish = plans.pop(key, None)
                    if (
                        not wish
                        or wish.action != "wish"
                        or body.action != "reserve"
                        or wish.label != body.label
                    ):
                        raise HTTPException(409, "expense_changed")
                plans[body.author, body.operation] = body
            case "date":
                entry = next((r for r in undated if (r.author, r.operation) == key), None)
                if not entry:
                    raise HTTPException(409, "expense_changed")
                entry.month = body.month
                spent, undated, needs_date = category_total(book, body.month, body.category)
            case "cancel" | "paid":
                plan = plans.pop(key, None)
                if not plan:
                    raise HTTPException(409, "expense_changed")
                if body.action == "paid":
                    if db.get(Expense, (me, body.operation)):
                        raise HTTPException(409, "expense_changed")
                    row = ExpenseInput(
                        author=body.author,
                        relation=body.relation,
                        operation=body.operation,
                        month=body.month,
                        label=plan.label,
                        cents=body.cents,
                        own_paid=body.cents,
                        peer_paid=0,
                        beneficiary="both",
                        uses=[ExpenseUse(label=body.category, cents=body.cents)],
                    )
                    add_entry(db, me, p, row, row.model_dump(mode="json", by_alias=True))
                    deliveries[key] = plan
                    spent += row.cents
        db.add(
            BudgetEvent(
                author=me, relation=body.relation, operation=body.operation, payload=payload
            )
        )
    reserved = sum(plan.cents for plan in plans.values())
    alert = not alerted and 0 < threshold <= spent + reserved
    if alert:
        db.add(
            BudgetEvent(
                author=me,
                relation=body.relation,
                operation=uuid4(),
                payload=payload | {"action": "alert"},
            )
        )
    db.commit()
    limit = limits.get(body.category, 0)
    return BudgetView(
        needs_date=needs_date,
        configured=body.category in limits,
        family_limit=sum(limits.values()),
        limit=limit,
        threshold=threshold,
        spent=spent,
        reserved=reserved,
        available=limit - spent - reserved,
        deliveries=list(deliveries.values()),
        alert=(alert or alerted) and not acknowledged,
        plans=list(plans.values()),
        undated=undated,
    )


class PurchaseReceipt(Base):
    __tablename__ = "purchase_receipts"
    __table_args__ = (
        ForeignKeyConstraint(["author", "operation"], ["expenses.author", "expenses.operation"]),
        UniqueConstraint("request_id", "side"),
    )
    author: Mapped[UUID] = mapped_column(primary_key=True)
    operation: Mapped[UUID] = mapped_column(primary_key=True)
    request_id: Mapped[UUID]
    receiver: Mapped[UUID]
    intent: Mapped[UUID] = mapped_column(unique=True)
    side: Mapped[str]
    split: Mapped[bool]
    applied: Mapped[bool]
