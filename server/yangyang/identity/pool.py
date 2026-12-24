"""Small local billing simulation. Only sum byte counts across accounts."""

from hashlib import sha256
from uuid import uuid4

from fastapi import HTTPException
from pydantic import Field
from sqlalchemy import func, select

from . import capacity
from .billing import Bill, bills, decide, effective
from .models import Account, CapacityOrder, CloudSample, Person
from .schema import Model


class PoolChange(Model):
    owner: str
    key: str
    version: str
    action: str
    gb: int = Field(ge=0, le=200, strict=True)


class PoolSlot(Model):
    key: str
    version: str
    label: str
    manager: bool
    status: str
    gb: int
    used: int


class Term(Model):
    version: str
    expires: str
    over: int
    cancelled: bool
    extra: int


class PoolView(Model):
    terms: list[Term]
    owner: str
    personal: int
    shared: int
    enabled: bool
    remaining: int
    bills: list[Bill]
    slots: list[PoolSlot]


def term_version(order, now, total):
    snapshot = (
        order.receipt,
        order.expires,
        order.billing,
        effective(order, now),
        order.shares,
        total,
    )
    return sha256(str(snapshot).encode()).hexdigest()


def usage(db, owner):
    return (
        db.scalar(
            select(func.sum(CloudSample.size_bytes)).where(
                CloudSample.owner == owner, ~CloudSample.held
            )
        )
        or 0
    )


def change_slot(order, slot, change, occupied, available, demand):
    def reject():
        raise HTTPException(409, "refresh_pool")

    if change.version != slot.version:
        reject()
    action = change.action
    if slot.manager:
        if action == "offer" and change.gb:
            status = "active" if slot.status == "active" else "pending"
        elif action == "revoke" and slot.status in ("pending", "active"):
            status = "closed"
        else:
            reject()
    elif action == "accept" and slot.status == "pending":
        if occupied or demand > min(available, slot.gb * 1000):
            reject()
        status = "active"
    elif (action, slot.status) in (("decline", "pending"), ("leave", "active")):
        status = "closed"
    else:
        reject()
    entry = {
        "status": status,
        "gb": change.gb if slot.manager else slot.gb,
        "version": str(uuid4()),
    }
    order.shares = {**order.shares, slot.key: entry}


def pool(db, account, change=None):
    from ..family.assign import roster
    from ..family.models import Membership

    me = account.account_id
    offers = []
    terms = []
    decision = None
    slots = []
    limit = 5000
    shared = remaining = 0
    enabled = occupied = False
    target = None
    homes = select(Membership.family_id).join(Person).where(Person.account_id == me)
    peers = select(Person.account_id).join(Membership).where(Membership.family_id.in_(homes))
    # Lock potential payers and the caller in stable order before reading balances.
    locked = db.scalars(
        select(Account.account_id)
        .where((Account.account_id == me) | Account.account_id.in_(peers))
        .order_by(Account.account_id)
        .with_for_update()
    ).all()
    total = usage(db, me)
    now = capacity.clock()
    orders = db.scalars(
        select(CapacityOrder).where(
            (CapacityOrder.owner == me)
            | CapacityOrder.owner.in_(peers)
            | (CapacityOrder.billing["next"].as_string() == account.public_id),
            CapacityOrder.expires > now,
        )
    ).all()
    for order in orders:
        manager = order.owner == me
        if manager:
            # The purchaser controls renewal. Billing transfers only this term.
            version = term_version(order, now, total)
            terms.append(
                Term(
                    version=version,
                    expires=order.expires.isoformat(),
                    over=max(0, total - 5000),
                    cancelled=order.cancelled,
                    extra=order.extra,
                )
            )
            if change and change.action == "unsubscribe":
                if (
                    change.owner != account.public_id
                    or change.version != version
                    or change.key != "term"
                ):
                    raise HTTPException(409, "refresh_pool")
                db.refresh(order, with_for_update=True)
                if capacity.clock() >= order.expires or version != term_version(
                    order, capacity.clock(), total
                ):
                    raise HTTPException(409, "refresh_pool")
                order.cancelled = True
                return pool(db, account)
        if order.extra == 50:
            if manager:
                occupied = True
                limit = 55000
            continue
        payer = db.get(Account, order.owner)
        settled = effective(order, now)
        if settled:
            offers.extend(bills(order, {}, payer, account, now))
        if order.owner not in locked or not payer.active:
            continue
        person = db.scalar(select(Person).where(Person.account_id == order.owner))
        if person is None:
            continue
        pairs = roster(db, (None, payer, person), lock=True)
        parties = {}
        payer_used = max(0, usage(db, order.owner) - 5000)
        consumed = payer_used
        mine = None
        candidates = []
        for ref, (source, label) in pairs.items():
            member = db.scalar(select(Membership).where(Membership.member_ref == ref))
            user = db.get(Person, member.person_id).account_id
            key = f"{order.number}/{source}/{ref}"
            parties[key] = db.get(Account, user), label, db.get(Person, member.person_id)
            entry = order.shares.get(key, {})
            status = entry.get("status", "none")
            used = 0
            if status == "active":
                used = max(0, usage(db, user) - 5000)
                consumed += used
                if user == me:
                    mine = (used, entry["gb"])
            if not manager and (user != me or status not in ("pending", "active")):
                continue
            slot = PoolSlot(
                key=key,
                version=entry.get("version", ""),
                manager=manager,
                label=label
                if manager
                else f"{person.nickname} · {payer.public_id} · {label.split(' · ')[-1]}",
                gb=entry.get("gb", 0),
                status=status,
                used=used,
            )
            slots.append(slot)
            if change and slot.key == change.key:
                candidates.append(slot)
        for bill in [] if settled else bills(order, parties, payer, account, now):
            offers.append(bill)
            if (
                change
                and change.key == bill.key
                and change.action in ("take", "refuse", "cancel", "propose")
            ):
                decision = order, bill, change, parties, person, now
        available = max(0, 200000 - consumed)
        if manager or mine:
            occupied = True
            enabled = True
            shared, cap = (payer_used, 200) if manager else mine
            remaining = available
            limit = 5000 + min(cap * 1000, shared + available)
        for slot in candidates:
            target = order, slot, available
    if change:
        if change.owner != account.public_id:
            raise HTTPException(409, "refresh_pool")
        if decision:
            # A roster change can invalidate a quote while the request waits.
            original = decision[0]
            prior = original.billing
            db.refresh(original, with_for_update=True)
            if prior != original.billing or capacity.clock().date() != now.date():
                raise HTTPException(409, "refresh_bill")
            decide(*decision)
            return pool(db, account)
        if not target:
            raise HTTPException(409, "refresh_pool")
        order, slot, available = target
        change_slot(order, slot, change, occupied, available, max(0, total - 5000))
        if change.action == "accept":
            account.migration = {"receipt": order.receipt, "key": slot.key}
        return pool(db, account)
    return PoolView(
        terms=terms,
        owner=account.public_id,
        personal=min(total, 5000),
        shared=shared,
        enabled=enabled,
        remaining=remaining,
        bills=offers,
        slots=slots,
    ), limit
