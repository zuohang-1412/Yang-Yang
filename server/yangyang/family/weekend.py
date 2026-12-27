"""One shared task per invitation, independent of private records."""

from datetime import datetime, timedelta, timezone
from time import time
from uuid import UUID

from fastapi import HTTPException, Response
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.models import ChildManager
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import WorkReader, check_device, links, reader
from .models import Family


class Weekend(Base):
    __tablename__ = "weekends"
    seq: Mapped[int] = mapped_column(primary_key=True)
    task: Mapped[UUID] = mapped_column(unique=True)
    child: Mapped[UUID]
    parent: Mapped[UUID]
    data: Mapped[dict] = mapped_column(JSON)


class WeekendChange(Model):
    task: UUID
    peer: WorkReader
    wish: str
    start: int
    action: str
    revision: int


class WeekendTask(Model):
    task: UUID
    peer: WorkReader
    artist: str
    incoming: bool
    wish: str
    start: int
    proposal: int
    state: str
    revision: int


class WeekendBoard(Model):
    choices: list[WorkReader]
    tasks: list[WeekendTask]


def binding(peer):
    return (
        peer.family,
        peer.child_member,
        peer.parent_member,
        peer.authorization,
        peer.verification,
    )


@router.get("/weekend", operation_id="weekendBoard")
def board(current: Current, db: DB, response: Response) -> WeekendBoard:
    check_device(current, response)
    kid = current[2].person_id
    account = current[1].account_id
    query = links().subquery()
    active = {}
    choices = []
    for row in db.execute(
        select(query).where((query.c.person_id == kid) | (query.c.account_id == account))
    ):
        peer = reader(row)
        active[(row.person_id, row.account_id, binding(peer))] = peer
        if row.person_id == kid:
            choices.append(peer)
    tasks = []
    for w in db.scalars(
        select(Weekend)
        .where((Weekend.child == kid) | (Weekend.parent == account))
        .order_by(Weekend.seq)
    ):
        d = w.data
        peer = active.get((w.child, w.parent, binding(WorkReader(**d["last"]["peer"]))))
        if not peer:
            continue
        tasks.append(
            WeekendTask(
                task=w.task,
                peer=peer,
                artist=db.get(Person, w.child).nickname,
                incoming=w.parent == account,
                **d["card"],
            )
        )
    return WeekendBoard(choices=choices, tasks=tasks)


@router.post("/weekend", operation_id="changeWeekend")
def change(body: WeekendChange, current: Current, db: DB, response: Response) -> WeekendBoard:
    lock_self(db, current)
    check_device(current, response)
    conflict = HTTPException(409, "weekend_changed")
    peer = body.peer
    query = links().where(
        Account.public_id == peer.public_id,
        Family.family_id == peer.family,
        ChildManager.authorization_ref == peer.authorization,
    )
    row = next((r for r in db.execute(query.with_for_update()) if reader(r) == peer), None)
    if not row:
        raise conflict
    incoming = current[1].account_id == row.account_id
    if not incoming and current[2].person_id != row.person_id:
        raise conflict
    w = db.scalar(select(Weekend).where(Weekend.task == body.task).with_for_update())
    last = body.model_dump(mode="json") | {"incoming": incoming}
    if w and (
        w.child != row.person_id
        or w.parent != row.account_id
        or binding(WorkReader(**w.data["last"]["peer"])) != binding(peer)
    ):
        raise conflict
    # A recipient may already have acted before the sender retries.
    if w and (w.data["last"] == last or w.data.get("request") == last):
        return board(current, db, response)
    if not 0 < body.start < 4200000000000 or body.start % 60000:
        raise conflict
    if body.action in ("invite", "move", "accept") and (
        body.start <= time() * 1000
        or datetime.fromtimestamp(body.start / 1000, timezone(timedelta(hours=8))).weekday() < 5
    ):
        raise conflict
    if not w:
        if (
            incoming
            or body.action != "invite"
            or body.revision != 0
            or body.wish not in ("去图书馆", "去公园", "一起骑车", "露营")
        ):
            raise conflict
        w = Weekend(task=body.task, child=row.person_id, parent=row.account_id)
        db.add(w)
        card = {
            "start": body.start,
            "proposal": 0,
            "state": "pending",
            "wish": body.wish,
            "revision": 1,
        }
    else:
        card = w.data["card"].copy()
        if (
            body.revision != card["revision"]
            or body.wish != card["wish"]
            or card["state"] not in ("accepted", "pending")
        ):
            raise conflict
        if (
            not incoming
            and body.action == "move"
            and card["state"] == "accepted"
            and not card["proposal"]
            and body.start != card["start"]
        ):
            card["proposal"] = body.start
        elif body.start != (card["proposal"] or card["start"]):
            raise conflict
        elif (
            incoming
            and body.action in ("accept", "decline")
            and (card["proposal"] or card["state"] == "pending")
        ):
            if body.action == "accept":
                card.update(start=body.start, state="accepted")
            elif not card["proposal"]:
                card["state"] = "declined"
            card["proposal"] = 0
        elif not incoming and body.action == "withdraw" and card["proposal"]:
            card["proposal"] = 0
        elif body.action == "cancel" and (not incoming or card["state"] == "accepted"):
            card.update(state="cancelled", proposal=0)
        else:
            raise conflict
        card["revision"] += 1
    request = last if body.action in ("invite", "move") else w.data["request"]
    w.data = {"last": last, "card": card, "request": request}
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result
