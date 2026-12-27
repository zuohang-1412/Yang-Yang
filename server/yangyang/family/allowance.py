"""Shared chore agreements and separate personal pocket money."""

from datetime import datetime
from uuid import UUID
from zoneinfo import ZoneInfo

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Person
from yangyang.identity.schema import Model

from .annual import Selection
from .api import router
from .child_works import WorkReader, check_device, links, reader
from .focus import StudyClock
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


class GrowthChange(Model):
    kind: str
    key: UUID
    peer: WorkReader
    year: int
    revision: int
    action: str


class GrowthMemory(Model):
    kind: str
    key: UUID
    partner: ChorePeer
    title: str
    year: int
    revision: int
    state: str


class AllowanceBoard(Model):
    stars: int
    memories: list[GrowthMemory]
    choices: list[ChorePeer]
    tasks: list[ChoreCard]
    entries: list[AllowanceChange]


def focus_year(started_ms: int) -> int:
    return datetime.fromtimestamp(started_ms / 1000, ZoneInfo("Asia/Shanghai")).year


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
    memories = []
    selected = {
        (r.kind, r.key): r
        for r in db.scalars(
            select(Selection).where((Selection.child == kid) | (Selection.parent == account))
        )
    }

    def project(kind, key, peer, title, year):
        row = selected.get((kind, key))
        state = row.state if row else "available"
        if peer.as_child or state == "shared":
            memories.append(
                GrowthMemory(
                    kind=kind,
                    key=key,
                    partner=peer,
                    title=title,
                    year=year,
                    revision=row.revision if row else 0,
                    state=state,
                )
            )

    for (child, _, _), peer in active.items():
        clock = db.get(StudyClock, db.get(Person, child).account_id)
        if not clock:
            continue
        target = peer.link.model_dump(mode="json", by_alias=True)
        for entry in clock.data["items"]:
            if entry["state"] == "完成" and entry["reader"] == [target]:
                year = focus_year(entry["started"])
                project(
                    "专注",
                    UUID(entry["record"]),
                    peer,
                    entry["category"] + " · " + entry["goal"],
                    year,
                )

    stars = 0
    for item in db.scalars(
        select(Agreement)
        .where((Agreement.child == kid) | (Agreement.parent == account))
        .order_by(Agreement.seq.desc())
    ):
        data = item.data
        if item.parent is None:
            entries.append(AllowanceChange(**data))
            continue
        confirmed = data["state"] == "confirm"
        if confirmed and item.child == kid:
            stars += 1
        peer = active.get((item.child, item.parent, binding(WorkReader(**data["peer"][0]))))
        if peer:
            if confirmed and data.get("year"):
                project("家务勋章", item.key, peer, data["title"], data["year"])
            tasks.append(
                ChoreCard(
                    key=item.key,
                    partner=peer,
                    title=data["title"],
                    state=data["state"],
                    mine=data["by_child"] == peer.as_child,
                )
            )
    return AllowanceBoard(
        stars=stars, memories=memories, choices=list(active.values()), tasks=tasks, entries=entries
    )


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
                if action == "confirm":
                    data["year"] = datetime.now(ZoneInfo("Asia/Shanghai")).year
                item.data = data
    if not item:
        db.add(Agreement(key=body.key, child=child, parent=parent, data=data))
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result


@router.post("/growth-memory", operation_id="changeGrowthMemory")
def change_memory(
    body: GrowthChange, current: Current, db: DB, response: Response
) -> AllowanceBoard:
    lock_self(db, current)
    check_device(current, response)
    conflict = HTTPException(409, "growth_changed")
    match = next(
        (k for k, p in partners(db, current, True) if p.as_child and p.link == body.peer), None
    )
    if not match:
        raise conflict
    child, parent, _ = match
    source = next(
        (
            m
            for m in board(current, db, response).memories
            if m.kind == body.kind
            and m.key == body.key
            and m.partner.link == body.peer
            and m.year == body.year
            and m.revision == body.revision
        ),
        None,
    )
    if not source:
        raise conflict
    transitions = {
        ("available", "pick"): "picked",
        ("picked", "share"): "shared",
        ("picked", "remove"): "available",
        ("shared", "remove"): "available",
    }
    state = transitions.get((source.state, body.action))
    if not state:
        raise conflict
    row = db.get(Selection, (body.kind, body.key), with_for_update=True)
    if not row:
        row = Selection(kind=body.kind, key=body.key, child=child)
        db.add(row)
    row.parent = parent
    row.state = state
    row.revision = body.revision + 1
    db.flush()
    result = board(current, db, response)
    db.commit()
    return result
