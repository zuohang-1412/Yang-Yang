"""One shared cursor per course, with separate personal observations."""

from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.models import ChildManager
from yangyang.children.parents import valid_manager
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device


class Course(Base):
    __tablename__ = "language_courses"
    child: Mapped[UUID] = mapped_column(primary_key=True)
    language: Mapped[str] = mapped_column(primary_key=True)
    textbook: Mapped[str] = mapped_column(primary_key=True)
    track: Mapped[str] = mapped_column(primary_key=True)
    payload: Mapped[dict] = mapped_column(JSON)


class CourseEntry(Model):
    language: str = Field(max_length=24)
    textbook: str = Field(max_length=64)
    track: str
    level: str = Field(max_length=24)
    unit: str = Field(max_length=32)
    sound: str = Field(max_length=32)
    observation: str = Field(max_length=160)
    revision: int = Field(strict=True, ge=0)


class CourseUpdate(CourseEntry):
    authorization: UUID


class CourseChild(Model):
    authorization: UUID
    nickname: str
    entries: list[CourseEntry]


class CourseBoard(Model):
    children: list[CourseChild]


@router.get("/language-progress", operation_id="languageProgress")
def progress(current: Current, db: DB, response: Response) -> CourseBoard:
    check_device(current, response)
    account = current[1].account_id
    m, c = ChildManager, Course
    query = (
        select(m, Person.nickname, c)
        .select_from(m)
        .join(Person, Person.person_id == m.child_id)
        .outerjoin(c, c.child == m.child_id)
        .where(
            m.account_id == account,
            m.suspended_at.is_(None),
            m.starts_at <= func.clock_timestamp(),
            m.ends_at.is_(None) | (m.ends_at > func.clock_timestamp()),
        )
        .order_by(m.authorization_ref, c.language, c.textbook, c.track)
    )
    children = {}
    for manager, nickname, course in db.execute(query):
        ref = manager.authorization_ref
        if ref not in children:
            children[ref] = CourseChild(authorization=ref, nickname=nickname, entries=[])
        if course:
            data = course.payload
            children[ref].entries.append(
                CourseEntry(
                    language=course.language,
                    textbook=course.textbook,
                    track=course.track,
                    level=data["level"],
                    unit=data["unit"],
                    sound=data["sound"],
                    revision=data["revision"],
                    observation=data["notes"].get(str(account), ""),
                )
            )
    return CourseBoard(children=list(children.values()))


@router.post("/language-progress", operation_id="saveLanguage")
def save(body: CourseUpdate, current: Current, db: DB, response: Response) -> CourseBoard:
    account, _ = lock_self(db, current)
    db.refresh(current[0])
    check_device(current, response)
    manager = db.scalar(
        select(ChildManager)
        .where(
            ChildManager.account_id == account.account_id,
            ChildManager.authorization_ref == body.authorization,
        )
        .with_for_update()
    )
    conflict = HTTPException(409, "course_changed")
    if not valid_manager(manager, db.scalar(select(func.clock_timestamp()))):
        raise conflict
    if (
        body.track not in ("主线", "拼读")
        or (body.track == "主线" and body.sound)
        or not all(
            v.strip() and v.strip() == v
            for v in (body.language, body.textbook, body.level, body.unit)
        )
    ):
        raise HTTPException(422, "invalid_course")
    db.get(Person, manager.child_id, with_for_update=True)
    key = (manager.child_id, body.language, body.textbook, body.track)
    row = db.get(Course, key, with_for_update=True)
    # Both the child and the course lock may have blocked past expiry.
    if not valid_manager(manager, db.scalar(select(func.clock_timestamp()))):
        raise conflict
    if not row:
        row = Course(
            child=manager.child_id,
            language=body.language,
            textbook=body.textbook,
            track=body.track,
            payload={"revision": 0, "notes": {}},
        )
        db.add(row)
    if row.payload["revision"] != body.revision:
        raise conflict
    row.payload = {
        "level": body.level,
        "unit": body.unit,
        "sound": body.sound,
        "revision": body.revision + 1,
        "notes": row.payload["notes"] | {str(account.account_id): body.observation},
    }
    db.flush()
    result = progress(current, db, response)
    db.commit()
    return result
