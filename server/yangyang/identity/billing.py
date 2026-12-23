"""Only the current simulated term. Original purchaser keeps order and pool."""

from datetime import datetime, timedelta
from uuid import uuid4

from fastapi import HTTPException

from .schema import Model


class Bill(Model):
    key: str
    version: str
    label: str
    sender: bool
    status: str
    effective: str
    expires: str
    months: int
    cents: int
    payer: str


def effective(order, now):
    r = order.billing
    if not r.get("accepted"):
        return False
    date = datetime.fromisoformat(r["effective"])
    return now >= date and ("lost" not in r or datetime.fromisoformat(r["lost"]) >= date)


def bills(order, parties, owner, me, now):
    record = order.billing
    key = record.get("key")
    when = (now + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
    status = "ready"
    if effective(order, now):
        if me.public_id in (record["buyer"], record["next"]):
            sender = me.public_id == record["buyer"]
            yield Bill(
                key=key,
                version=record["version"],
                sender=sender,
                label=record["next"] if sender else record["buyer"],
                status="effective",
                effective=record["effective"],
                expires=order.expires.isoformat(),
                months=order.months,
                cents=order.cents,
                payer=record["next"],
            )
        return
    if key in parties and "lost" not in record:
        date = datetime.fromisoformat(record["effective"])
        if record["accepted"]:
            status = "scheduled"
        elif now < date:
            status = "waiting"
        if status != "ready":
            when = date
    sender = owner.account_id == me.account_id
    for ref, (user, label, _) in parties.items():
        if status == "ready":
            if not sender or when >= order.expires:
                continue
        elif ref != key or (not sender and user.account_id != me.account_id):
            continue
        yield Bill(
            key=ref,
            version=record.get("version", "") + "/" + when.isoformat(),
            label=label if sender else owner.public_id,
            sender=sender,
            status=status,
            effective=when.isoformat(),
            expires=order.expires.isoformat(),
            months=order.months,
            cents=order.cents,
            payer=owner.public_id,
        )


def decide(order, bill, change, parties, person, now):
    allowed = {
        ("ready", True): {"propose"},
        ("waiting", True): {"cancel"},
        ("waiting", False): {"take", "refuse"},
        ("scheduled", False): {"cancel"},
        ("scheduled", True): {"cancel"},
    }
    if change.version != bill.version or change.action not in allowed.get(
        (bill.status, bill.sender), set()
    ):
        raise HTTPException(409, "refresh_bill")
    record = {"version": str(uuid4())}
    if change.action in ("take", "propose"):
        _, source, target = bill.key.split("/")
        user, _, peer = parties[bill.key]
        record.update(
            key=bill.key,
            effective=bill.effective,
            accepted=change.action == "take",
            buyer=bill.payer,
            next=user.public_id,
            source=source,
            target=target,
            left=str(person.person_id),
            right=str(peer.person_id),
            proposed=order.billing["proposed"] if change.action == "take" else now.isoformat(),
            accepted_at=now.isoformat() if change.action == "take" else None,
        )
    order.billing = record
