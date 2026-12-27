"""Version-bound paragraph grants. Never return a private record key to readers."""

from json import loads
from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import PrivateRecord
from yangyang.identity.schema import Model

from .api import router
from .child_works import ChildManager, WorkReader, check_device, links, reader
from .models import Family


class Excerpt(Base):
    __tablename__ = "excerpts"
    ticket: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID]
    child: Mapped[UUID]
    recipient: Mapped[UUID]
    record: Mapped[UUID]
    version: Mapped[int]
    paragraph: Mapped[int]
    target: Mapped[dict] = mapped_column(JSON)
    active: Mapped[bool]


class ExcerptKey(Model):
    ticket: UUID


class ExcerptSend(ExcerptKey):
    record: UUID
    version: int
    paragraph: int = Field(ge=0)
    text: str
    reader: WorkReader


class ExcerptText(Model):
    text: str


class ExcerptInbox(ExcerptKey):
    artist: str


class ExcerptSent(ExcerptKey):
    record: UUID
    reader: WorkReader
    text: str


class ExcerptBoard(Model):
    sent: list[ExcerptSent]
    received: list[ExcerptInbox]


def paragraph(db, owner, ref):
    source = db.get(PrivateRecord, (owner, "diary", ref.record), with_for_update=True)
    if not source or not source.payload or source.version != ref.version:
        return None
    data = loads(source.payload)
    if (
        data.get("subject") != "自己"
        or data.get("kind", "日记") != "日记"
        or data.get("journalFamily") is not None
        or data.get("trashedAt") is not None
        or any(data.get(k) for k in ("date", "journal", "recipients", "memberKey"))
        or not isinstance(data.get("body"), str)
    ):
        return None
    parts = data["body"].split("\n")
    return parts[ref.paragraph].strip() if ref.paragraph < len(parts) else None


def resolve(db, child, target):
    row = db.execute(
        links()
        .where(
            ChildManager.child_id == child,
            ChildManager.authorization_ref == target.authorization,
            Family.family_id == target.family,
        )
        .with_for_update()
    ).first()
    if row and reader(row) == target:
        return row.account_id
    return None


def live(db, grant):
    if not grant.active or resolve(db, grant.child, WorkReader(**grant.target)) != grant.recipient:
        return None
    artist = db.scalar(
        select(Person.nickname)
        .join(Account, Account.account_id == Person.account_id)
        .where(Person.person_id == grant.child, Account.account_id == grant.owner, Account.active)
    )
    text = paragraph(db, grant.owner, grant)
    if (
        artist
        and text
        and db.scalar(
            select(Excerpt.active).where(Excerpt.ticket == grant.ticket).with_for_update()
        )
    ):
        return artist, text
    return None


@router.get("/excerpts", operation_id="excerpts")
def board(current: Current, db: DB, response: Response) -> ExcerptBoard:
    check_device(current, response)
    owner = current[1].account_id
    result = ExcerptBoard(sent=[], received=[])
    for g in db.scalars(
        select(Excerpt)
        .where(Excerpt.active, (Excerpt.owner == owner) | (Excerpt.recipient == owner))
        .order_by(Excerpt.ticket)
    ):
        value = live(db, g)
        if not value:
            continue
        artist, text = value
        if g.owner == owner:
            result.sent.append(
                ExcerptSent(
                    ticket=g.ticket, record=g.record, reader=WorkReader(**g.target), text=text
                )
            )
        else:
            result.received.append(ExcerptInbox(ticket=g.ticket, artist=artist))
    return result


@router.post("/excerpts/open", operation_id="openExcerpt")
def read(body: ExcerptKey, current: Current, db: DB, response: Response) -> ExcerptText:
    check_device(current, response)
    grant = db.get(Excerpt, body.ticket)
    if grant and grant.recipient == current[1].account_id and (value := live(db, grant)):
        return ExcerptText(text=value[1])
    raise HTTPException(404, "unavailable")


@router.post("/excerpts/send", operation_id="sendExcerpt")
def send(body: ExcerptSend, current: Current, db: DB, response: Response) -> ExcerptKey:
    check_device(current, response)
    lock_self(db, current)
    owner = current[1].account_id
    child = current[2].person_id
    recipient = resolve(db, child, body.reader)
    if (
        not recipient
        or recipient == owner
        or not body.text
        or paragraph(db, owner, body) != body.text
    ):
        raise HTTPException(409, "changed")
    values = {
        "owner": owner,
        "child": child,
        "recipient": recipient,
        "record": body.record,
        "version": body.version,
        "paragraph": body.paragraph,
        "target": body.reader.model_dump(mode="json", by_alias=True),
        "active": True,
    }
    existing = db.get(Excerpt, body.ticket, with_for_update=True)
    if not existing:
        db.add(Excerpt(ticket=body.ticket, **values))
    elif any(getattr(existing, k) != v for k, v in values.items()):
        raise HTTPException(409, "changed")
    db.commit()
    return ExcerptKey(ticket=body.ticket)


@router.post("/excerpts/revoke", operation_id="revokeExcerpt")
def revoke(body: ExcerptKey, current: Current, db: DB, response: Response) -> ExcerptKey:
    check_device(current, response)
    lock_self(db, current)
    grant = db.get(Excerpt, body.ticket, with_for_update=True)
    if not grant or grant.owner != current[1].account_id:
        raise HTTPException(404, "unavailable")
    grant.active = False
    db.commit()
    return body


class ExcerptHistory(ExcerptSent):
    active: bool


class RecapEntry(Model):
    artist: str
    home: str
    text: str


class ExcerptReview(Model):
    history: list[ExcerptHistory]
    recap: list[RecapEntry]


class ReviewScope(Model):
    family: str


@router.post("/excerpts/review", operation_id="reviewExcerpts")
def review(body: ReviewScope, current: Current, db: DB, response: Response) -> ExcerptReview:
    check_device(current, response)
    owner = current[1].account_id
    result = ExcerptReview(history=[], recap=[])
    query = select(Excerpt).order_by(Excerpt.ticket)
    if body.family:
        query = query.where(
            Excerpt.recipient == owner,
            Excerpt.active,
            Excerpt.target["family"].as_string() == body.family,
        )
    else:
        query = query.where(Excerpt.owner == owner)
    for grant in db.scalars(query):
        target = WorkReader(**grant.target)
        value = live(db, grant)
        if grant.owner == owner:
            result.history.append(
                ExcerptHistory(
                    ticket=grant.ticket,
                    record=grant.record,
                    reader=target,
                    text=value[1] if value else paragraph(db, owner, grant) or "",
                    active=bool(value),
                )
            )
        elif value:
            result.recap.append(RecapEntry(artist=value[0], home=target.home, text=value[1]))
    return result
