"""Owner-only reversible quarantine for synthetic samples."""

from datetime import datetime, timedelta
from hashlib import sha256

from fastapi import HTTPException
from sqlalchemy import select

from . import capacity
from .models import Account, CapacityOrder, CloudSample, Person
from .pool import pool
from .schema import Model

DAY = timedelta(days=1)
RULE = "descending-whole-files-v1"


class MigrationRequest(Model):
    owner: str
    action: str
    version: str


class Reminder(Model):
    at: str


class RiskFile(Model):
    sample: int
    checksum: str
    size: int
    held: bool


class MigrationView(Model):
    owner: str
    version: str
    deadline: str
    days: int
    excess: int
    files: list[RiskFile]
    alerts: list[Reminder]
    notices: list[Reminder]
    ready: bool
    restorable: bool


def entitlement(db, account, state):
    from ..family.assign import roster
    from ..family.models import Membership

    receipt = state.get("receipt")
    if not receipt:
        return None
    order = db.scalar(select(CapacityOrder).where(CapacityOrder.receipt == receipt))
    if not order or order.owner == account.account_id:
        return order
    key = state.get("key")
    if order.shares.get(key, {}).get("status") != "active":
        return None
    payer = db.get(Account, order.owner)
    person = db.scalar(select(Person).where(Person.account_id == order.owner))
    if payer.active and person:
        for ref, (source, _) in roster(db, (None, payer, person), lock=True).items():
            if key == f"{order.number}/{source}/{ref}":
                member = db.scalar(select(Membership).where(Membership.member_ref == ref))
                if db.get(Person, member.person_id).account_id == account.account_id:
                    return order
    return None


def migration(db, account, request):
    if request.owner != account.public_id:
        raise HTTPException(409, "refresh_migration")
    _, limit = pool(db, account)
    db.refresh(account)
    if not account.active:
        raise HTTPException(409, "inactive")
    state = account.migration
    order = entitlement(db, account, state)
    rows = db.scalars(
        select(CloudSample)
        .where(CloudSample.owner == account.account_id)
        .order_by(CloudSample.sample.desc())
        .with_for_update()
    ).all()
    now = capacity.clock()
    used = sum(r.size_bytes for r in rows if not r.held)
    excess = max(0, used - limit)
    deadline = (
        order.expires + 90 * DAY
        if excess and limit == 5000 and order and now >= order.expires
        else None
    )
    days = max(0, -((now - deadline) // DAY)) if deadline else 0
    snapshot = [
        (r.sample, r.size_bytes, sha256(r.content.encode()).hexdigest(), r.held) for r in rows
    ]
    stamp = sha256(
        str(
            (
                RULE,
                account.public_id,
                state.get("receipt"),
                state.get("key"),
                deadline,
                limit,
                snapshot,
            )
        ).encode()
    ).hexdigest()
    notices = state.get("notices", []) if state.get("stamp") == stamp else []
    alerts = state.get("alerts", []) if state.get("stamp") == stamp else []
    if (
        request.action == "remind"
        and deadline
        and (not alerts or now >= datetime.fromisoformat(alerts[-1]) + DAY)
    ):
        alerts = [*alerts, now.isoformat()]
        account.migration = {**state, "stamp": stamp, "notices": notices, "alerts": alerts}
    version = sha256(str((stamp, alerts, notices, days == 0)).encode()).hexdigest()
    targets = []
    balance = excess
    for r in rows:
        if not r.held and balance > 0:
            targets.append(r)
            balance -= r.size_bytes
    restorable = bool(any(r.held for r in rows) and sum(r.size_bytes for r in rows) <= limit)
    times = [datetime.fromisoformat(t) for t in notices]
    ready = bool(
        deadline
        and now >= deadline
        and len(alerts) >= 2
        and len(times) >= 2
        and order.expires <= times[0] <= times[-1] - DAY
        and times[-1] < deadline
    )
    action = request.action
    if action not in ("view", "remind"):
        if request.version != version:
            raise HTTPException(409, "refresh_migration")
        if (
            action == "ack"
            and deadline
            and alerts
            and (not times or datetime.fromisoformat(alerts[-1]) > times[-1])
            and now < deadline
            and (not times or now - times[-1] >= DAY)
        ):
            account.migration = {**state, "stamp": stamp, "notices": [*notices, now.isoformat()]}
        elif action == "hold" and ready:
            for row in targets:
                row.held = True
        elif action == "restore" and restorable:
            for row in rows:
                row.held = False
            account.migration = {k: v for k, v in state.items() if k in ("receipt", "key")}
        else:
            raise HTTPException(409, "refresh_migration")
        db.flush()
        return migration(db, account, request.model_copy(update={"action": "view"}))
    selected = {r.sample for r in targets}
    return MigrationView(
        owner=account.public_id,
        version=version,
        deadline=deadline.isoformat() if deadline else "",
        days=days,
        excess=excess,
        ready=ready,
        restorable=restorable,
        files=[
            RiskFile(sample=i, size=size, checksum=digest, held=held)
            for i, size, digest, held in snapshot
            if held or i in selected
        ],
        alerts=[Reminder(at=t) for t in (alerts if excess else state.get("alerts", []))],
        notices=[Reminder(at=t) for t in (notices if excess else state.get("notices", []))],
    )
