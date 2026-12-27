"""Shared chore agreements and separate personal pocket money."""

from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import WorkReader, check_device, links, reader
from .weekend import binding


class Agreement(Base):
    __tablename__ = "chore_agreements"
    seq: Mapped[int] = mapped_column(primary_key=True)
    key: Mapped[UUID] = mapped_column(unique=True)
    child: Mapped[UUID]
    parent: Mapped[UUID | None]
    data: Mapped[dict] = mapped_column(JSON)


class AllowanceChange(Model):
    key: UUID
    peer: list[WorkReader] = Field(max_length=1)
    action: str
    title: str = Field(min_length=1, max_length=48)
    cents: int = Field(strict=True, ge=0, le=999999999)


class ChorePeer(Model):
    link: WorkReader
    name: str
    as_child: bool


class ChoreCard(Model):
    key: UUID
    partner: ChorePeer
    title: str
    state: str
    mine: bool


class AllowanceBoard(Model):
    choices: list[ChorePeer]
    tasks: list[ChoreCard]
    entries: list[AllowanceChange]


def partners(db, current, lock=False):
    kid, account = current[2].person_id, current[1].account_id
    q = links().subquery()
    query = select(q).where((q.c.person_id == kid) | (q.c.account_id == account))
    for row in db.execute(query.with_for_update() if lock else query):
        child = db.get(Person, row.person_id)
        if not child.account_id:
            continue
        peer = reader(row)
        own = kid == row.person_id
        yield (
            (row.person_id, row.account_id, binding(peer)),
            ChorePeer(link=peer, name=peer.nickname if own else child.nickname, as_child=own),
        )


@router.get("/allowance", operation_id="allowanceBoard")
def board(current: Current, db: DB, response: Response) -> AllowanceBoard:
    check_device(current, response)
    kid, account = current[2].person_id, current[1].account_id
    active = dict(partners(db, current))
    tasks = []
    entries = []
    for item in db.scalars(
        select(Agreement)
        .where((Agreement.child == kid) | (Agreement.parent == account))
        .order_by(Agreement.seq.desc())
    ):
        data = item.data
        if item.parent is None:
            entries.append(AllowanceChange(**data))
            continue
        peer = active.get((item.child, item.parent, binding(WorkReader(**data["peer"][0]))))
        if peer:
            tasks.append(
                ChoreCard(
                    key=item.key,
                    partner=peer,
                    title=data["title"],
                    state=data["state"],
                    mine=data["by_child"] == peer.as_child,
                )
            )
    return AllowanceBoard(choices=list(active.values()), tasks=tasks, entries=entries)


@router.post("/allowance", operation_id="changeAllowance")
def change(body: AllowanceChange, current: Current, db: DB, response: Response) -> AllowanceBoard:
    lock_self(db, current)
    check_device(current, response)
    conflict = HTTPException(409, "allowance_changed")
    invalid = HTTPException(422, "allowance_invalid")
    if not body.title.strip() or not body.title.isprintable():
        raise invalid
    data = body.model_dump(mode="json")
    action = body.action
    child = current[2].person_id
    parent = None
    if body.peer:
        if body.cents:
            raise invalid
        match = next((k for k, p in partners(db, current, True) if p.link == body.peer[0]), None)
        if not match:
            raise conflict
        child, parent, _ = match
    elif action not in ("income", "expense", "wish") or not body.cents:
        raise invalid
    item = db.scalar(select(Agreement).where(Agreement.key == body.key).with_for_update())
    if item and (item.child != child or item.parent != parent):
        raise conflict
    if not parent:
        if item and item.data != data:
            raise conflict
    else:
        own = child == current[2].person_id
        if not item:
            if action != "offer":
                raise conflict
            data.update(by_child=own, state="offer", history=["offer"])
        else:
            data = item.data.copy()
            author = data["by_child"]
            if body.title != data["title"] or binding(body.peer[0]) != binding(
                WorkReader(**data["peer"][0])
            ):
                raise conflict
            steps = {
                "offer": (None, author),
                "accept": ("offer", not author),
                "decline": ("offer", not author),
                "done": ("accept", True),
                "confirm": ("done", False),
            }
            if action not in steps or steps[action][1] != own:
                raise conflict
            if action not in data["history"]:
                if steps[action][0] != data["state"]:
                    raise conflict
                data.update(state=action, history=[*data["history"], action])
                item.data = data
    if not item:
        db.add(Agreement(key=body.key, child=child, parent=parent, data=data))
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result
