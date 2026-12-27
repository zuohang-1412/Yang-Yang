"""Only the approved text copy crosses the device boundary."""

from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, String, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import WorkReader, check_device
from .excerpts import ExcerptKey, RecapEntry, resolve


class Interest(Base):
    __tablename__ = "interests"
    ticket: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID]
    child: Mapped[UUID]
    recipient: Mapped[UUID]
    target: Mapped[dict] = mapped_column(JSON)
    text: Mapped[str] = mapped_column(String(500))
    active: Mapped[bool]


class InterestCopy(ExcerptKey):
    text: str = Field(min_length=1, max_length=500)
    reader: WorkReader


class InterestBoard(Model):
    sent: list[InterestCopy]
    received: list[RecapEntry]


@router.get("/interests", operation_id="interests")
def interests(current: Current, db: DB, response: Response) -> InterestBoard:
    check_device(current, response)
    user = current[1].account_id
    result = InterestBoard(sent=[], received=[])
    for row in db.scalars(
        select(Interest)
        .where(Interest.active, (Interest.owner == user) | (Interest.recipient == user))
        .order_by(Interest.ticket)
    ):
        target = WorkReader(**row.target)
        if row.owner == user:
            result.sent.append(InterestCopy(ticket=row.ticket, text=row.text, reader=target))
        elif artist := live_artist(db, row):
            result.received.append(RecapEntry(artist=artist, home=target.home, text=row.text))
    return result


def live_artist(db, row):
    if not row.active or resolve(db, row.child, WorkReader(**row.target)) != row.recipient:
        return None
    return db.scalar(
        select(Person.nickname)
        .join(Account, Account.account_id == Person.account_id)
        .where(Person.person_id == row.child, Account.account_id == row.owner, Account.active)
    )


@router.post("/interests", operation_id="sendInterest")
def send_interest(body: InterestCopy, current: Current, db: DB, response: Response) -> ExcerptKey:
    check_device(current, response)
    lock_self(db, current)
    owner = current[1].account_id
    child = current[2].person_id
    recipient = resolve(db, child, body.reader)
    if not recipient or owner == recipient or not body.text.strip():
        raise HTTPException(409, "changed")
    values = {
        "owner": owner,
        "child": child,
        "recipient": recipient,
        "text": body.text,
        "target": body.reader.model_dump(mode="json", by_alias=True),
        "active": True,
    }
    row = db.get(Interest, body.ticket, with_for_update=True)
    if not row:
        db.add(Interest(ticket=body.ticket, **values))
    elif any(getattr(row, k) != v for k, v in values.items()):
        raise HTTPException(409, "changed")
    db.commit()
    return ExcerptKey(ticket=body.ticket)


@router.post("/interests/revoke", operation_id="revokeInterest")
def revoke_interest(body: ExcerptKey, current: Current, db: DB, response: Response) -> ExcerptKey:
    check_device(current, response)
    lock_self(db, current)
    row = db.get(Interest, body.ticket, with_for_update=True)
    if not row or row.owner != current[1].account_id:
        raise HTTPException(404, "unavailable")
    row.active = False
    row.text = ""
    db.commit()
    return body
