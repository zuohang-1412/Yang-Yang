"""Local simulated receipts. No payment or cloud provider."""

from calendar import monthrange
from datetime import UTC, datetime, timedelta

from fastapi import HTTPException
from pydantic import Field
from sqlalchemy import select

from .models import Account, CapacityOrder
from .schema import Model

PRICES = {(50, 1): 300, (50, 12): 3000, (200, 1): 900, (200, 12): 9000}


class CapacityRequest(Model):
    owner: str
    receipt: str = Field(pattern=r"^[a-f0-9-]{36}$")
    number: int = Field(ge=1, le=2147483647)
    extra: int
    months: int
    cents: int


class CapacityState(Model):
    owner: str
    receipt: str
    number: int
    extra: int
    months: int
    cents: int
    expires: str
    grace_end: str
    active: bool


def expiry(now, months):
    year, index = divmod(now.year * 12 + now.month - 1 + months, 12)
    month = index + 1
    return now.replace(year=year, month=month, day=min(now.day, monthrange(year, month)[1]))


def clock():
    return datetime.now(UTC)


def capacity(db, account, request=None):
    owner = account.account_id
    db.execute(select(Account.account_id).where(Account.account_id == owner).with_for_update())
    last = db.scalar(
        select(CapacityOrder)
        .where(CapacityOrder.owner == owner)
        .order_by(CapacityOrder.number.desc())
        .limit(1)
    )
    now = clock()
    if request:
        if (
            request.owner != account.public_id
            or PRICES.get((request.extra, request.months)) != request.cents
        ):
            raise HTTPException(409, "invalid_quote")
        existing = db.scalar(
            select(CapacityOrder).where(
                CapacityOrder.owner == owner, CapacityOrder.receipt == request.receipt
            )
        )
        if existing:
            if existing.number != last.number:
                raise HTTPException(409, "check_capacity")
            if any(
                getattr(existing, key) != getattr(request, key)
                for key in ("number", "extra", "months", "cents")
            ):
                raise HTTPException(409, "receipt_conflict")
        else:
            if request.number != (last.number if last else 0) + 1 or (last and last.expires > now):
                raise HTTPException(409, "check_capacity")
            last = CapacityOrder(
                owner=owner,
                **request.model_dump(exclude={"owner"}),
                started=now,
                expires=expiry(now, request.months),
            )
            db.add(last)
            account.migration = {"receipt": last.receipt}
    return CapacityState(
        owner=account.public_id,
        receipt=last.receipt if last else "",
        number=last.number if last else 0,
        extra=last.extra if last else 0,
        months=last.months if last else 0,
        cents=last.cents if last else 0,
        expires=last.expires.isoformat() if last else "",
        grace_end=(last.expires + timedelta(days=90)).isoformat() if last else "",
        active=bool(last and now < last.expires),
    )
