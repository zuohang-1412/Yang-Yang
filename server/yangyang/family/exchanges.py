"""Explicit gift snapshots, scoped to one accepted handover."""

from uuid import UUID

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


class ExchangeShare(Base):
    __tablename__ = "exchange_shares"
    grant_id: Mapped[UUID] = mapped_column(primary_key=True)
    payload: Mapped[dict] = mapped_column(JSON)


class ExchangeCommand(Model):
    grant_id: UUID
    action: str
    revision: int = 0
    gift_id: str = ""
    spent: int = 0
    received: int = 0
    person: str = ""
    occasion: str = ""
    note: str = ""


class ExchangeBook(Model):
    spent: int
    received: int


class ExchangeNote(Model):
    person: str
    occasion: str
    note: str


class ExchangePermission(Model):
    gift_id: str
    scope: str


class ExchangeState(Model):
    revision: int
    expires_at: str
    permissions: list[ExchangePermission]
    books: list[ExchangeBook]
    notes: list[ExchangeNote]


@router.post("/gift-exchange", operation_id="giftExchange")
def exchange(body: ExchangeCommand, current: Current, db: DB) -> ExchangeState:
    actor = current[1].account_id
    grant, source, now = current_grant(db, body.grant_id, actor, side="either")
    verify_care_session(current, db)
    owner = actor == grant.sender_id
    if (
        grant.manager_ref
        or grant.status != "accepted"
        or not grant.taken_at
        or not grant.starts_at <= now < grant.ends_at
        or not source.recipient_ref
        or (not owner and body.action != "view")
    ):
        raise HTTPException(404, "exchange_unavailable")
    row = db.get(ExchangeShare, grant.grant_id)
    member = str(source.recipient_ref)
    data = row.payload if row else {"revision": 0, "book": {}, "note": {}, "member": member}
    if member != data["member"]:
        raise HTTPException(404, "exchange_unavailable")
    rev = data["revision"]
    if body.action != "view":
        key = body.gift_id
        try:
            key = str(UUID(key))
        except ValueError:
            raise HTTPException(422, "invalid_exchange") from None
        update = None
        if (
            body.action == "book"
            and 0 < body.spent <= 9999999999
            and 0 <= body.received <= 9999999999
        ):
            scope = "book"
            update = {"spent": body.spent, "received": body.received}
        elif (
            body.action == "note"
            and body.person.strip()
            and body.occasion.strip()
            and max(map(len, [body.person, body.occasion, body.note])) <= 48
        ):
            scope = "note"
            update = {"person": body.person, "occasion": body.occasion, "note": body.note}
        elif body.action in ("removeBook", "removeNote"):
            scope = body.action[6:].lower()
        else:
            raise HTTPException(422, "invalid_exchange")
        values = dict(data[scope])
        if values.get(key) != update:
            if rev != body.revision:
                raise HTTPException(409, "exchange_changed")
            if update is None:
                values.pop(key)
            else:
                values[key] = update
            rev += 1
            data = {**data, scope: values, "revision": rev}
            if row:
                row.payload = data
            else:
                db.add(ExchangeShare(grant_id=grant.grant_id, payload=data))
    state = ExchangeState(
        revision=rev if owner else 0,
        expires_at=grant.ends_at.isoformat(),
        permissions=[
            ExchangePermission(gift_id=k, scope=s) for s in ("book", "note") for k in data[s]
        ]
        if owner
        else [],
        books=list(data["book"].values()),
        notes=list(data["note"].values()),
    )
    db.commit()
    return state
