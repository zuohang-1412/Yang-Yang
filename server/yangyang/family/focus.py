"""One server clock per child. Parent reads are projections of live grants."""

from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, ForeignKey, func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.models import ChildManager, ChildOrigin
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .annual import Selection
from .api import router
from .child_works import WorkReader, WorkText, check_device, links, reader
from .models import Family


class StudyClock(Base):
    __tablename__ = "study_clocks"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    data: Mapped[dict] = mapped_column(JSON)


class FocusAction(Model):
    action: Literal["开始", "暂停", "继续", "完成", "未完成", "分享", "撤回"]
    revision: int
    record: str = Field(default="", max_length=36)
    category: str = Field(default="", max_length=8)
    goal: str = Field(default="", max_length=60)
    reader: list[WorkReader] = Field(default=[], max_length=1)


class FocusItem(Model):
    record: str
    category: str
    goal: str
    state: str
    granted: bool
    started: int
    elapsed: int
    reader: list[WorkReader]


class FocusBoard(Model):
    revision: int
    items: list[FocusItem]
    readers: list[WorkReader]


def advance(rows, cmd, now):
    conflict = HTTPException(409, "focus_changed")
    active = rows[-1] if rows and rows[-1]["state"] in ("计时中", "已暂停") else None
    action = cmd.action
    if action == "开始":
        if active or cmd.category not in ("阅读", "作业", "兴趣") or not cmd.goal.strip():
            raise conflict
        rows.append(
            {
                "record": str(uuid4()),
                "category": cmd.category,
                "goal": cmd.goal.strip(),
                "started": now,
                "since": now,
                "elapsed": 0,
                "state": "计时中",
                "reader": [],
            }
        )
    elif action in ("分享", "撤回"):
        row = next((r for r in rows if r["record"] == cmd.record), None)
        if (
            not row
            or row["state"] != "完成"
            or bool(row["reader"]) != (action == "撤回")
            or bool(cmd.reader) != (action == "分享")
        ):
            raise conflict
        row["grantRevision"] = cmd.revision
        row["reader"] = cmd.model_dump(mode="json", by_alias=True)["reader"]
    else:
        if (
            not active
            or (action == "暂停" and active["state"] != "计时中")
            or (action == "继续" and active["state"] != "已暂停")
        ):
            raise conflict
        if active["state"] == "计时中":
            active["elapsed"] += max(0, now - active["since"])
        active["since"] = now
        active["state"] = {"继续": "计时中", "暂停": "已暂停"}.get(action, action)


def received_focus(db, allowed):
    query = (
        select(allowed, StudyClock, Person)
        .join(Person, Person.person_id == allowed.c.person_id)
        .join(Account, Account.account_id == Person.account_id)
        .join(StudyClock, StudyClock.owner == Account.account_id)
        .where(Account.active)
    )
    for row in db.execute(query):
        target = reader(row).model_dump(mode="json", by_alias=True)
        for item in row.StudyClock.data["items"]:
            if item["state"] == "完成" and item["reader"] == [target]:
                yield WorkText(
                    artist=row.Person.nickname,
                    title=item["category"] + " · " + item["goal"],
                    body=f"专注 {item['elapsed'] // 1000} 秒",
                )


def run_clock(db, current, response, cmd=None):
    if cmd and cmd.reader:
        db.execute(
            select(Account.account_id)
            .where(Account.public_id.in_([current[1].public_id, cmd.reader[0].public_id]))
            .order_by(Account.account_id)
            .with_for_update()
        ).all()
    account, person = lock_self(db, current)
    check_device(current, response)
    if not db.get(ChildOrigin, person.person_id):
        raise HTTPException(403, "child_required")
    clock = db.get(StudyClock, account.account_id)
    data = clock.data if clock else {"revision": 0, "items": []}
    now = int(db.scalar(select(func.clock_timestamp())).timestamp() * 1000)
    query = links().where(ChildManager.child_id == person.person_id)
    if cmd and cmd.revision != data["revision"]:
        if cmd.revision + 1 != data["revision"] or data["last"] != cmd.model_dump(mode="json"):
            raise HTTPException(409, "focus_changed")
    elif cmd:
        if cmd.action == "分享":
            if not cmd.reader:
                raise HTTPException(409, "focus_changed")
            target = cmd.reader[0]
            row = db.execute(
                query.where(
                    Family.family_id == target.family,
                    ChildManager.authorization_ref == target.authorization,
                ).with_for_update()
            ).first()
            if not row or reader(row) != target:
                raise HTTPException(409, "focus_changed")
        items = [dict(r) for r in data["items"]]
        advance(items, cmd, now)
        if cmd.action == "撤回":
            selection = db.get(Selection, ("专注", UUID(cmd.record)), with_for_update=True)
            if selection:
                selection.reset()
        data = {"items": items, "revision": cmd.revision + 1, "last": cmd.model_dump(mode="json")}
        if not clock:
            clock = StudyClock(owner=account.account_id)
            db.add(clock)
        clock.data = data
    readers = [reader(r) for r in db.execute(query)]
    eligible = [r.model_dump(mode="json", by_alias=True) for r in readers]
    items = []
    for entry in data["items"]:
        item = dict(entry)
        item.pop("grantRevision", None)
        item["granted"] = bool(item["reader"])
        if item["reader"] and item["reader"][0] not in eligible:
            item["reader"] = []
        since = item.pop("since")
        if item["state"] == "计时中":
            item["elapsed"] += max(0, now - since)
        items.append(FocusItem(**item))
    result = FocusBoard(revision=data["revision"], items=items, readers=readers)
    db.commit()
    return result


@router.get("/focus", operation_id="focusBoard")
def focus_board(current: Current, db: DB, response: Response) -> FocusBoard:
    return run_clock(db, current, response)


@router.post("/focus", operation_id="changeFocus")
def change_focus(body: FocusAction, current: Current, db: DB, response: Response) -> FocusBoard:
    return run_clock(db, current, response, body)
