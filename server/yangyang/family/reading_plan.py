"""Child-only reading ledger alongside the account's private schedule."""

from datetime import datetime, timedelta, timezone
from hashlib import sha256
from json import dumps
from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import select, tuple_

from yangyang.children.models import ChildManager, ChildOrigin, GrowthEntry
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.cards import PersonalSchedule, plan_state
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device, links

CARD = "共读卡 · 猜猜下一页"
FMT = "%Y-%m-%d %H:%M"


class ReadingChange(Model):
    operation: UUID
    revision: str = Field(max_length=64)
    action: str
    title: str = Field(min_length=1, max_length=48)
    page: int = Field(strict=True, ge=0, le=99999)
    slot: str = Field(max_length=16)
    edition: str = Field("", max_length=40)


class ReadingBook(Model):
    edition: str = ""
    title: str
    page: int
    solo: int = 0
    joint: int = 0


class ReadingLesson(Model):
    title: str
    slot: str


class ReadingBoard(Model):
    revision: str
    lessons: list[ReadingLesson]
    books: list[ReadingBook]
    plans: list[ReadingChange]


def snapshot(current, db, response, writing=False):
    check_device(current, response)
    query = links().where(ChildManager.child_id == current[2].person_id)
    grants = db.execute(query.with_for_update() if writing else query).all()
    if not db.get(ChildOrigin, current[2].person_id):
        raise HTTPException(409, "reading_unavailable")
    # Only use activity ids from currently eligible authors, never the quote.
    ids = list(
        db.scalars(
            select(GrowthEntry.entry_id).where(
                GrowthEntry.activity == "read",
                tuple_(GrowthEntry.member_ref, GrowthEntry.author).in_(
                    [(r.child_member, r.account_id) for r in grants]
                ),
            )
        )
    )
    row = db.get(PersonalSchedule, current[1].account_id)
    data = row.data if row else {}
    journal = data.get("reading", [])
    books = {}
    if ids:
        books[CARD] = ReadingBook(title=CARD, page=0, joint=len(ids))
    plans = []
    for entry in journal:
        item = ReadingChange(**entry)
        if item.action == "plan":
            plans.append(item)
        else:
            book = books.setdefault(
                (item.title, item.edition),
                ReadingBook(title=item.title, edition=item.edition, page=item.page),
            )
            book.page = item.page
            if item.action == "solo":
                book.solo += 1
            else:
                book.joint += 1
    lessons = [
        ReadingLesson(slot=s, title=p["title"])
        for s, p in sorted(data.get("plans", {}).items())
        if plan_state(data, s) == "planned"
    ]
    source = [sorted(map(str, grants)), sorted(map(str, ids)), data]
    revision = sha256(dumps(source, sort_keys=True).encode()).hexdigest()
    return row, ReadingBoard(
        revision=revision, books=list(books.values()), lessons=lessons, plans=plans
    )


@router.get("/reading-plan", operation_id="readingBoard")
def board(current: Current, db: DB, response: Response) -> ReadingBoard:
    return snapshot(current, db, response)[1]


@router.post("/reading-plan", operation_id="saveReading")
def save(body: ReadingChange, current: Current, db: DB, response: Response) -> ReadingBoard:
    account, _ = lock_self(db, current)
    db.refresh(current[0])
    row, view = snapshot(current, db, response, True)
    conflict = HTTPException(409, "reading_changed")
    invalid = HTTPException(422, "reading_invalid")
    journal = row.data.get("reading", []) if row else []
    payload = body.model_dump(mode="json")
    for entry in journal:
        if entry["operation"] == payload["operation"]:
            if ReadingChange(**entry) != body:
                raise conflict
            return view
    if view.revision != body.revision:
        raise conflict
    if body.action == "plan":
        if not any(
            b.title == body.title and b.edition == body.edition and b.page == body.page
            for b in view.books
        ):
            raise conflict
        try:
            start = datetime.strptime(body.slot, FMT)
        except ValueError:
            raise invalid from None
        if start.strftime(FMT) != body.slot or start <= datetime.now(
            timezone(timedelta(hours=8))
        ).replace(tzinfo=None):
            raise invalid
        for item in [*view.lessons, *view.plans]:
            delta = (start - datetime.strptime(item.slot, FMT)).total_seconds() / 60
            if -20 < delta < (60 if isinstance(item, ReadingLesson) else 20):
                raise conflict
    elif (
        body.action not in ("solo", "joint")
        or body.slot
        or not body.page
        or body.title.strip() != body.title
        or not body.title.isprintable()
        or body.edition.strip() != body.edition
        or not body.edition.isprintable()
        or body.title == CARD
    ):
        raise invalid
    if row is None:
        row = PersonalSchedule(owner=account.account_id, data={})
        db.add(row)
    row.data = row.data | {"reading": [*journal, payload]}
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result
