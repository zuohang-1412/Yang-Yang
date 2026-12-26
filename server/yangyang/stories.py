from datetime import UTC, date, datetime
from typing import Literal
from uuid import UUID
from zoneinfo import ZoneInfo

from fastapi import APIRouter, HTTPException, Request
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Mapped, mapped_column

from .care.scope import eligible, lock_scope
from .children.models import ChildManager, ParentLink
from .database import Base
from .identity.api import DB, Current, digest
from .identity.schema import Model, Problem

router = APIRouter(prefix="/v1", responses={422: {"model": Problem}, 409: {"model": Problem}})


class Story(Base):
    __tablename__ = "family_stories"
    event: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    child: Mapped[UUID]
    parent: Mapped[UUID]
    elder: Mapped[UUID]
    ticket: Mapped[str]
    day: Mapped[str]
    invited: Mapped[bool]
    parent_text: Mapped[str]
    elder_text: Mapped[str]
    parent_shared: Mapped[bool]
    elder_shared: Mapped[bool]
    parent_closed: Mapped[bool]
    elder_closed: Mapped[bool]


class StoryTarget(Model):
    person: str
    ticket: str
    family: str
    child: str
    parent: str
    elder: str


class StoryItem(Model):
    target: StoryTarget
    event: str
    day: str
    primary: bool
    invited: bool
    mine: str
    shared: bool
    closed: bool
    received: str
    source: str


class StoryBoard(Model):
    targets: list[StoryTarget]
    items: list[StoryItem]


class StoryAction(Model):
    event: UUID
    action: Literal["create", "invite", "write", "share", "withdraw"]
    target: str = ""
    day: str = ""
    quote: str = Field(default="", max_length=280)


class StoryResult(Model):
    saved: bool


def story_day(now: datetime) -> date:
    return now.astimezone(ZoneInfo("Asia/Shanghai")).date()


def options(query):
    return query.add_columns(ChildManager.authorization_ref, ParentLink.role.label("parent_role"))


def target(request, row):
    scope = (
        row.family_id,
        row.child_ref,
        row.authorization_ref,
        row.invitation_id,
        row.recipient_ref,
    )
    role = {
        "maternal_grandmother": "姥姥",
        "maternal_grandfather": "姥爷",
        "paternal_grandfather": "爷爷",
        "paternal_grandmother": "奶奶",
    }[row.role]
    parent = "爸爸" if row.parent_role == "father" else "妈妈"
    return StoryTarget(
        person=f"member:{row.family_id}:{row.child_ref}",
        ticket=digest(request, "story", str(scope)).hex(),
        family=row.family_name,
        child=f"{row.child_name} · {str(row.child_ref)[-6:]}",
        parent=f"{parent} · {row.sender_name}",
        elder=f"{role} · {row.recipient_name} · {row.yangyang_id}",
    )


def check(request, db, story):
    rows = db.execute(options(lock_scope(db, story.parent, story.elder, story.family)))
    return next((t for row in rows if (t := target(request, row)).ticket == story.ticket), None)


@router.get("/stories", operation_id="familyStories")
def board(request: Request, current: Current, db: DB) -> StoryBoard:
    if not current[0].trusted:
        raise HTTPException(403, "trusted_device_required")
    actor = current[1].account_id
    targets = [target(request, r) for r in db.execute(options(eligible(actor)))]
    items = []
    rows = db.scalars(
        select(Story)
        .where((Story.parent == actor) | ((Story.elder == actor) & Story.invited))
        .order_by(Story.day.desc(), Story.event)
        .with_for_update(read=True)
    ).all()
    by_parent = {actor: {t.ticket: t for t in targets}}
    for s in rows:
        if s.parent not in by_parent:
            by_parent[s.parent] = {
                t.ticket: t
                for t in (target(request, r) for r in db.execute(options(eligible(s.parent))))
            }
        dest = by_parent[s.parent].get(s.ticket)
        if not dest:
            continue
        primary = s.parent == actor
        items.append(
            StoryItem(
                target=dest,
                event=str(s.event),
                day=s.day,
                primary=primary,
                invited=s.invited,
                mine=s.parent_text if primary else s.elder_text,
                shared=s.parent_shared if primary else s.elder_shared,
                closed=s.parent_closed if primary else s.elder_closed,
                source=(dest.elder if primary else dest.parent)
                if (s.elder_shared if primary else s.parent_shared)
                else "",
                received=(s.elder_text if s.elder_shared else "")
                if primary
                else (s.parent_text if s.parent_shared else ""),
            )
        )
    return StoryBoard(targets=targets, items=items)


@router.post("/stories", operation_id="changeStory")
def change(body: StoryAction, request: Request, current: Current, db: DB) -> StoryResult:
    if not current[0].trusted:
        raise HTTPException(403, "trusted_device_required")
    actor = current[1].account_id
    conflict = HTTPException(409, "story_unavailable")
    quote = body.quote.strip()
    if body.action != "create" and (
        body.target or body.day or (body.action != "write" and body.quote)
    ):
        raise conflict
    if body.action in ("create", "write") and not quote:
        raise conflict
    if body.action == "create":
        try:
            day = date.fromisoformat(body.day)
        except ValueError:
            raise conflict from None
        if day.isoformat() != body.day or day > story_day(datetime.now(UTC)):
            raise conflict
        row = next(
            (
                r
                for r in db.execute(options(eligible(actor)))
                if target(request, r).ticket == body.target
            ),
            None,
        )
        if not row:
            raise conflict
        db.execute(
            insert(Story)
            .values(
                event=body.event,
                parent=actor,
                elder=row.recipient_id,
                family=row.family_id,
                child=row.child_id,
                ticket=body.target,
                day=body.day,
                invited=False,
                parent_text=quote,
                elder_text="",
                parent_shared=False,
                elder_shared=False,
                parent_closed=False,
                elder_closed=False,
            )
            .on_conflict_do_nothing()
        )
    s = db.get(Story, body.event, with_for_update=True)
    if not s or actor not in (s.parent, s.elder) or not check(request, db, s):
        raise conflict
    primary = actor == s.parent
    if body.action == "create":
        if not primary or (s.ticket, s.day, s.parent_text) != (body.target, body.day, quote):
            raise conflict
    elif body.action == "invite":
        if not primary or s.parent_closed:
            raise conflict
        s.invited = True
    elif not s.invited and not (primary and body.action == "withdraw"):
        raise conflict
    elif body.action == "write":
        if primary or s.elder_closed or s.elder_text not in ("", quote):
            raise conflict
        s.elder_text = quote
    elif body.action == "withdraw":
        if primary:
            s.parent_closed = True
            s.parent_text = ""
            s.parent_shared = False
        elif s.elder_text or s.elder_closed:
            s.elder_closed = True
            s.elder_text = ""
            s.elder_shared = False
        else:
            raise conflict
    elif primary and s.parent_text:
        s.parent_shared = True
    elif not primary and s.elder_text:
        s.elder_shared = True
    else:
        raise conflict
    db.commit()
    return StoryResult(saved=True)
