"""Separate weekly recording allowance. No book, payment or receipt access."""

from datetime import timedelta, timezone
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException
from sqlalchemy import JSON
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.care.api import verify_care_session
from yangyang.care.scope import current_grant
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

router = APIRouter(
    prefix="/v1/expenses", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)
LIMIT = 10000


class PurchaseWeek(Base):
    __tablename__ = "purchase_weeks"
    family: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    monday: Mapped[str] = mapped_column(primary_key=True)
    journal: Mapped[dict] = mapped_column(JSON)


class PurchaseCommand(Model):
    grant_id: UUID
    request_id: UUID
    action: str
    revision: int = 0
    monday: str = ""
    authorization_id: str = ""
    entry_id: str = ""
    cents: int = 0


class PurchaseLine(Model):
    entry_id: str
    cents: int
    status: str


class PurchaseState(Model):
    monday: str
    authorization_id: str
    revision: int
    replacing: bool
    remaining: int
    entries: list[PurchaseLine]
    status: str
    entry_id: str
    expires_at: str


def week_at(now):
    local = now.astimezone(timezone(timedelta(hours=8)))
    start = (local - timedelta(days=local.weekday())).replace(
        hour=0, minute=0, second=0, microsecond=0
    )
    return start.date().isoformat(), start + timedelta(days=7)


def unavailable():
    raise HTTPException(404, "purchase_unavailable")


@router.post("/delegated", operation_id="delegatedPurchase")
def delegated(body: PurchaseCommand, current: Current, db: DB) -> PurchaseState:
    actor = current[1].account_id
    try:
        grant, source, now = current_grant(db, body.grant_id, actor, side="either")
    except HTTPException:
        unavailable()
    verify_care_session(current, db)
    if (
        grant.manager_ref
        or grant.status != "accepted"
        or not grant.taken_at
        or now < grant.starts_at
        or not source.recipient_ref
    ):
        unavailable()
    # current_grant holds family + account locks until commit. One weekly pool
    # survives changing recipient, child, category and reissuing a grant.
    monday, end = week_at(now)
    key = (grant.family_id, grant.sender_id, monday)
    row = db.get(PurchaseWeek, key)
    data = (
        row.journal
        if row
        else {"revision": 0, "used": 0, "active": "", "requests": {}, "entries": []}
    )
    mine = actor == grant.sender_id
    ref = str(grant.grant_id)
    active = data["active"]
    visible = data.get("grant") == ref and data.get("member") == str(source.recipient_ref)
    action = body.action
    request = f"{actor}/{body.request_id}"
    previous = data["requests"].get(request)
    payload = body.model_dump(mode="json")
    entry_id = previous["entry"] if previous else body.entry_id
    if previous and previous["command"] != payload:
        unavailable()
    if (
        action not in ("approve", "reject")
        and body.entry_id
        or action != "record"
        and body.cents
        or action == "issue"
        and body.authorization_id
        or len(body.authorization_id) > 36
        or len(body.entry_id) > 36
    ):
        unavailable()
    if action != "view" and body.monday != monday:
        unavailable()
    if action == "issue" and mine:
        if previous:
            if not active or not visible or data["issued"] != request:
                unavailable()
        else:
            if body.revision != data["revision"] or (active and visible):
                unavailable()
            data["revision"] += 1
            active = str(uuid4())
            data.update(
                active=active,
                grant=ref,
                member=str(source.recipient_ref),
                issued=request,
                entries=[],
            )
            visible = True
    elif action == "view":
        if not mine and not (visible and active):
            unavailable()
    elif not active or not visible or body.authorization_id != active:
        unavailable()
    elif not previous:
        if action == "revoke" and mine:
            data["revision"] += 1
            active = data["active"] = ""
            data["entries"] = []
        elif action == "record" and not mine and 0 < body.cents <= 9999999999:
            fits = data["used"] + body.cents <= LIMIT
            if fits:
                data["used"] += body.cents
            entry_id = str(uuid4())
            data["entries"].append(
                {
                    "entry_id": entry_id,
                    "cents": body.cents,
                    "status": "recorded" if fits else "pending",
                }
            )
        elif mine and action in ("approve", "reject"):
            line = next((e for e in data["entries"] if e["entry_id"] == body.entry_id), None)
            if not line or line["status"] != "pending":
                unavailable()
            line["status"] = "approved" if action == "approve" else "rejected"
            if action == "approve":
                data["used"] += line["cents"]
        else:
            unavailable()
    if action != "view" and not previous:
        # Immutable event log retains the entry linkage and original outcome even
        # when revocation removes the active projection.
        data["requests"][request] = {
            "command": payload,
            "entry": entry_id,
            "at": now.isoformat(),
            "authorization": body.authorization_id or active,
            "outcome": next(
                (e["status"] for e in data["entries"] if e["entry_id"] == entry_id), action
            ),
        }
        if row:
            from sqlalchemy.orm.attributes import flag_modified

            flag_modified(row, "journal")
        else:
            db.add(PurchaseWeek(family=key[0], owner=key[1], monday=monday, journal=data))
    entries = data["entries"] if visible and active else []
    result = PurchaseState(
        monday=monday,
        revision=data["revision"] if mine else 0,
        replacing=bool(mine and active and not visible),
        authorization_id=active if visible else "",
        remaining=max(0, LIMIT - data["used"]),
        entries=entries,
        entry_id=entry_id,
        status=next((e["status"] for e in entries if e["entry_id"] == entry_id), action),
        expires_at=min(grant.ends_at, end).isoformat(),
    )
    db.commit()
    return result
