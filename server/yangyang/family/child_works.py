"""An explicit, revocable reference. Never copy the private record into family storage."""

from json import loads
from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, func, select
from sqlalchemy.orm import Mapped, aliased, mapped_column

from yangyang.children.models import ChildManager, ChildOrigin, GuardianVerification
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import PrivateRecord
from yangyang.identity.schema import Model

from .api import router
from .models import Family, Membership


class ChildWork(Base):
    __tablename__ = "child_works"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    record: Mapped[UUID] = mapped_column(primary_key=True)
    revision: Mapped[int]
    version: Mapped[int]
    reader: Mapped[dict] = mapped_column(JSON)


class WorkReader(Model):
    public_id: str
    nickname: str
    family: UUID
    home: str
    roster: int
    child_member: UUID
    parent_member: UUID
    authorization: UUID
    verification: int


class WorkCommand(Model):
    record: UUID
    version: int
    revision: int
    reader: list[WorkReader] = Field(max_length=1)


class WorkText(Model):
    artist: str
    title: str
    body: str


class Assistance(Model):
    home: str
    nickname: str
    public_id: str
    role: str
    school_age: bool


def assistance(db, kid):
    child, adult = aliased(Membership), aliased(Membership)
    m = ChildManager
    age = func.date_part("year", func.age(ChildOrigin.birth_date))
    query = (
        select(Family.name, Person.nickname, Account.public_id, m.role, age)
        .select_from(m)
        .join(ChildOrigin, ChildOrigin.child_id == m.child_id)
        .join(Account, Account.account_id == m.account_id)
        .join(Person, Person.account_id == Account.account_id)
        .join(child, child.person_id == m.child_id)
        .join(adult, (adult.family_id == child.family_id) & (adult.person_id == Person.person_id))
        .join(Family, Family.family_id == child.family_id)
        .where(
            m.child_id == kid,
            Account.active,
            m.suspended_at.is_(None),
            m.starts_at <= func.clock_timestamp(),
            m.ends_at.is_(None) | (m.ends_at > func.clock_timestamp()),
        )
        .order_by(Family.family_id, Account.public_id)
    )
    return [
        Assistance(
            home=h, nickname=n, public_id=i, role=r, school_age=a is not None and 7 <= a < 14
        )
        for h, n, i, r, a in db.execute(query)
    ]


class WorkBoard(Model):
    assistance: list[Assistance]
    readers: list[WorkReader]
    sent: list[WorkCommand]
    received: list[WorkText]


def links():
    child, parent = aliased(Membership), aliased(Membership)
    m, g = ChildManager, GuardianVerification
    return (
        select(
            child.person_id,
            Account.account_id,
            Account.public_id,
            Person.nickname,
            Family.family_id.label("family"),
            Family.name.label("home"),
            Family.roster_version.label("roster"),
            child.member_ref.label("child_member"),
            parent.member_ref.label("parent_member"),
            m.authorization_ref.label("authorization"),
            g.version.label("verification"),
        )
        .select_from(m)
        .join(g, (g.child_id == m.child_id) & (g.account_id == m.account_id))
        .join(Account, Account.account_id == m.account_id)
        .join(Person, Person.account_id == Account.account_id)
        .join(child, child.person_id == m.child_id)
        .join(
            parent, (parent.family_id == child.family_id) & (parent.person_id == Person.person_id)
        )
        .join(Family, Family.family_id == child.family_id)
        .where(
            Account.active,
            m.starts_at <= func.clock_timestamp(),
            m.suspended_at.is_(None),
            m.ends_at.is_(None) | (m.ends_at > func.clock_timestamp()),
            g.state == "verified",
            g.verified_at <= func.clock_timestamp(),
            g.valid_until.is_(None) | (g.valid_until > func.clock_timestamp()),
        )
    )


def reader(row):
    return WorkReader(**{k: getattr(row, k) for k in WorkReader.model_fields})


def note(source, person):
    if not source or not source.payload:
        return None
    data = loads(source.payload)
    if (
        data.get("subject") != "自己"
        or data.get("kind", "日记") != "日记"
        or data.get("journalFamily") is not None
        or data.get("trashedAt") is not None
        or any(
            data.get(k) for k in ("photo", "video", "date", "journal", "recipients", "memberKey")
        )
        or not data["body"].strip()
    ):
        return None
    return WorkText(artist=person.nickname, title=data.get("title", ""), body=data["body"])


def check_device(current, response):
    response.headers["Cache-Control"] = "no-store"
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")


@router.get("/child-works", operation_id="childWorks")
def board(current: Current, db: DB, response: Response) -> WorkBoard:
    check_device(current, response)
    owner = current[1].account_id
    readers = [
        reader(r) for r in db.execute(links().where(ChildManager.child_id == current[2].person_id))
    ]
    sent = [
        WorkCommand(
            record=w.record,
            version=w.version,
            revision=w.revision,
            reader=[WorkReader(**w.reader)] if w.reader else [],
        )
        for w in db.scalars(select(ChildWork).where(ChildWork.owner == owner))
    ]
    received = []
    allowed = links().where(Account.account_id == owner).subquery()
    query = (
        select(allowed, ChildWork, PrivateRecord, Person)
        .join(Person, Person.person_id == allowed.c.person_id)
        .join(Account, Account.account_id == Person.account_id)
        .join(ChildWork, ChildWork.owner == Account.account_id)
        .join(
            PrivateRecord,
            (PrivateRecord.owner == ChildWork.owner)
            & (PrivateRecord.kind == "diary")
            & (PrivateRecord.record == ChildWork.record)
            & (PrivateRecord.version == ChildWork.version),
        )
        .where(Account.active, ChildWork.reader["publicId"].as_string() == current[1].public_id)
    )
    for row in db.execute(query):
        if row.ChildWork.reader == reader(row).model_dump(mode="json", by_alias=True) and (
            value := note(row.PrivateRecord, row.Person)
        ):
            received.append(value)
    from .focus import received_focus

    received.extend(received_focus(db, allowed))
    return WorkBoard(
        assistance=assistance(db, current[2].person_id),
        readers=readers,
        sent=sent,
        received=received,
    )


@router.post("/child-works", operation_id="changeChildWork")
def change(body: WorkCommand, current: Current, db: DB, response: Response) -> WorkBoard:
    from .life import LifeCopy

    # Match the account order in life.lock_participants before locking the work.
    if body.reader:
        db.execute(
            select(Account.account_id)
            .where(Account.public_id.in_([current[1].public_id, body.reader[0].public_id]))
            .order_by(Account.account_id)
            .with_for_update()
        ).all()
    lock_self(db, current)
    check_device(current, response)
    owner = current[1].account_id
    conflict = HTTPException(409, "work_changed")
    work = db.get(ChildWork, (owner, body.record), with_for_update=True)
    target = {}
    if body.reader:
        own = select(Membership.member_ref).where(Membership.person_id == current[2].person_id)
        if (
            db.scalar(
                select(LifeCopy.arrival)
                .where(LifeCopy.sender.in_(own), LifeCopy.record == body.record)
                .limit(1)
            )
            is not None
        ):
            raise HTTPException(409, "life_share_active")
        source = db.get(PrivateRecord, (owner, "diary", body.record))
        if not note(source, current[2]) or source.version != body.version:
            raise conflict
        query = links().where(
            ChildManager.child_id == current[2].person_id,
            ChildManager.authorization_ref == body.reader[0].authorization,
            Family.family_id == body.reader[0].family,
        )
        row = db.execute(query.with_for_update()).first()
        if not row or reader(row) != body.reader[0]:
            raise conflict
        target = body.reader[0].model_dump(mode="json", by_alias=True)
    elif not work or work.version != body.version:
        raise conflict
    if not work:
        work = ChildWork(owner=owner, record=body.record, revision=0, reader={})
        db.add(work)
    if work.revision == body.revision and bool(work.reader) != bool(target):
        work.revision += 1
        work.reader = target
        work.version = body.version
    elif (
        work.revision != body.revision + 1 or work.reader != target or work.version != body.version
    ):
        raise conflict
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result
