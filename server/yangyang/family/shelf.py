"""One explicit handoff per edition. Never resolve a private title into a shared book."""

from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .models import Family, Membership


class ShelfRow(Base):
    __tablename__ = "shelf_books"
    book: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID]
    reader: Mapped[UUID | None]
    payload: Mapped[dict] = mapped_column(JSON)


class ShelfContact(Model):
    owner: UUID
    reader: UUID
    home: str
    name: str


class ShelfChange(Model):
    book: UUID
    revision: int = Field(strict=True, ge=0)
    action: str
    owner: str = ""
    reader: str = ""
    subject: str = Field("", max_length=24)
    title: str = Field("", max_length=64)
    language: str = Field("", max_length=24)
    level: str = Field("", max_length=24)
    edition: str = Field("", max_length=40)
    medium: str = ""
    chapter: str = Field("", max_length=48)
    mode: str = ""
    position: int = Field(0, strict=True, ge=0, le=999999)
    question: str = Field("", max_length=160)


class ShelfItem(Model):
    book: UUID
    revision: int
    owner: UUID
    mine: bool
    reader: str
    subject: str
    title: str
    language: str
    level: str
    edition: str
    medium: str
    chapter: str
    position: int
    solo: int
    joint: int
    questions: str


class ShelfBoard(Model):
    contacts: list[ShelfContact]
    books: list[ShelfItem]


def roster(db, current, writing=False):
    mine = select(Membership.family_id).where(Membership.person_id == current[2].person_id)
    query = (
        select(Membership, Family.name, Person.nickname, Account.public_id)
        .join(Family, Family.family_id == Membership.family_id)
        .join(Person, Person.person_id == Membership.person_id)
        .join(Account, Account.account_id == Person.account_id)
        .where(Membership.family_id.in_(mine), Account.active)
        .order_by(Membership.member_ref)
    )
    rows = db.execute(query.with_for_update(of=Membership) if writing else query).all()
    homes = {m.family_id: m.member_ref for m, *_ in rows if m.person_id == current[2].person_id}
    contacts = [
        ShelfContact(
            owner=homes[m.family_id], reader=m.member_ref, home=home, name=f"{name} · {code}"
        )
        for m, home, name, code in rows
        if m.family_id in homes
    ]
    return contacts


def visible(row, contacts):
    return any(
        (c.owner == row.owner or (c.owner == row.reader and c.reader == row.owner))
        for c in contacts
    )


@router.get("/bookshelf", operation_id="familyShelf")
def board(current: Current, db: DB, response: Response) -> ShelfBoard:
    check_device(current, response)
    contacts = roster(db, current)
    refs = {c.owner for c in contacts}
    books = []
    for row in db.scalars(
        select(ShelfRow)
        .where(ShelfRow.owner.in_(refs) | ShelfRow.reader.in_(refs))
        .order_by(ShelfRow.book)
    ):
        if not visible(row, contacts):
            continue
        mine = row.owner in refs
        data = row.payload.copy()
        notes = data.pop("notes")
        books.append(
            ShelfItem(
                book=row.book,
                owner=row.owner,
                mine=mine,
                reader=str(row.reader) if row.reader and mine else "",
                questions="\n".join(notes.get(str(current[1].account_id), [])),
                **data,
            )
        )
    return ShelfBoard(contacts=contacts, books=books)


@router.post("/bookshelf", operation_id="writeShelf")
def write(body: ShelfChange, current: Current, db: DB, response: Response) -> ShelfBoard:
    account, _ = lock_self(db, current)
    db.refresh(current[0])
    check_device(current, response)
    contacts = roster(db, current, True)
    conflict = HTTPException(409, "shelf_changed")
    invalid = HTTPException(422, "shelf_invalid")
    row = db.get(ShelfRow, body.book, with_for_update=True)
    if body.action == "add":
        owner = next((c.owner for c in contacts if str(c.owner) == body.owner), None)
        if not owner or row or body.revision:
            raise conflict
        meta = body.model_dump(
            include={"title", "language", "level", "edition", "medium", "subject"}
        )
        if body.medium not in ("纸书", "绘本", "音频") or any(
            not s or not s.isprintable() or s.strip() != s for s in meta.values()
        ):
            raise invalid
        if any(
            all(r.payload[k] == v for k, v in meta.items())
            for r in db.scalars(select(ShelfRow).where(ShelfRow.owner == owner))
        ):
            raise conflict
        row = ShelfRow(
            book=body.book, owner=owner, payload=dict(**meta, revision=0, solo=0, joint=0, notes={})
        )
        db.add(row)
    elif not row or not visible(row, contacts) or row.payload["revision"] != body.revision:
        raise conflict
    data = row.payload.copy()
    if body.action == "add" and not body.mode:
        if body.chapter or body.position or body.question:
            raise invalid
        data.update(chapter="", position=0)
    elif body.action in ("add", "read"):
        if (
            body.mode not in ("solo", "joint")
            or not body.chapter.strip()
            or not body.chapter.isprintable()
            or not body.question.isprintable()
            or (not body.position and data["medium"] != "音频")
        ):
            raise invalid
        data[body.mode] += 1
        data.update(position=body.position, chapter=body.chapter)
        if body.question.strip():
            notes = data["notes"].copy()
            key = str(account.account_id)
            notes[key] = [*notes.get(key, []), body.question.strip()]
            data["notes"] = notes
    elif body.action in ("grant", "revoke"):
        if not any(c.owner == row.owner for c in contacts):
            raise conflict
        if body.action == "grant":
            target = next(
                (
                    c.reader
                    for c in contacts
                    if c.owner == row.owner
                    and c.reader != row.owner
                    and str(c.reader) == body.reader
                ),
                None,
            )
            if not target or row.reader:
                raise conflict
            row.reader = target
        else:
            row.reader = None
    else:
        raise invalid
    row.payload = data | {"revision": body.revision + 1}
    try:
        db.flush()
    except IntegrityError:
        raise conflict from None
    result = board(current, db, response)
    db.commit()
    return result
