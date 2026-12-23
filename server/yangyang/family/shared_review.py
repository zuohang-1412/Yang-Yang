from uuid import UUID

from fastapi import HTTPException
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model

from .admin import adult
from .assign import Assignment, router
from .models import Membership, Partnership


class CourseNote(Base):
    __tablename__ = "course_notes"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    remaining: Mapped[int]


class SharedDecision(Model):
    relation: UUID
    item: UUID
    action: str
    revision: int = Field(ge=0, strict=True)
    count: int = Field(default=0, ge=0, le=99999, strict=True)


class ReviewItem(Model):
    item: UUID
    title: str
    due_ms: int
    received: bool
    state: str
    revision: int


class ReviewGroup(Model):
    relation: UUID
    family: UUID
    ended: bool
    transferable: bool
    remaining: str
    items: list[ReviewItem]


class SharedReview(Model):
    groups: list[ReviewGroup]


def changed():
    raise HTTPException(409, "review_changed")


def transition(row, source, actor, body, allowed):
    # Each side owns one decision. Only the recipient can accept or reject an offer.
    state, version, last = row.choices.get(source, ["open", 0, ""])
    action = body.action
    stamp = f"{actor}:{action}"
    if version == body.revision + 1 and last == stamp:
        return
    if version != body.revision or body.count:
        changed()
    if actor == source:
        options = {
            "open": {"keep": "kept", "cancel": "cancelled", "offer": "offered"},
            "kept": {"done": "done", "cancel": "cancelled", "offer": "offered"},
            "rejected": {"keep": "kept", "cancel": "cancelled", "offer": "offered"},
            "offered": {"withdraw": "kept"},
        }
    else:
        options = {
            "offered": {"accept": "accepted", "reject": "rejected"},
            "accepted": {"finish": "finished"},
        }
    target = options.get(state, {}).get(action)
    if not target or (action in ("offer", "accept") and not allowed):
        changed()
    row.choices = {**row.choices, source: [target, version + 1, stamp]}


def inspect(db, me, body=None):
    groups = []
    pairs = select(Partnership).where((Partnership.first_id == me) | (Partnership.second_id == me))
    if body:
        pairs = pairs.where(Partnership.invitation_id == body.relation).with_for_update()
    else:
        pairs = pairs.order_by(Partnership.invitation_id).with_for_update(read=True)
    for p in db.scalars(pairs):
        mine = db.get(Membership, (p.family_id, me))
        peer = db.get(Membership, (p.family_id, p.second_id if me == p.first_id else p.first_id))
        if not mine or not peer or not adult(db, mine):
            continue
        allowed = not (p.first_stopped or p.second_stopped) and bool(adult(db, peer))
        ended = bool(p.ended_at)
        relation = p.invitation_id
        note = db.get(CourseNote, (relation, me))
        if body and body.action == "courses":
            if body.item != relation or body.revision or (note and note.remaining != body.count):
                changed()
            if not note:
                db.add(CourseNote(relation=relation, owner=me, remaining=body.count))
            return
        items = []
        refs = [mine.member_ref, peer.member_ref]
        # A stopped share never supplies a live preview. Ended rows are frozen by roster().
        if allowed:
            rows = (
                select(Assignment)
                .where(
                    Assignment.sender.in_(refs),
                    Assignment.recipient.in_(refs),
                    Assignment.sender != Assignment.recipient,
                    Assignment.deleted_ms == 0,
                    Assignment.sender_ms == 0,
                    Assignment.recipient_ms == 0,
                )
                .order_by(Assignment.request_id)
            )
            if body:
                rows = rows.where(Assignment.request_id == body.item).with_for_update()
            for row in db.scalars(rows):
                actor, other = map(str, refs)
                if body:
                    if not ended:
                        changed()
                    source = other if body.action in ("accept", "reject", "finish") else actor
                    transition(row, source, actor, body, allowed)
                    return
                for source in (actor, other):
                    state, version, _ = row.choices.get(source, ["open", 0, ""])
                    if source == other and state not in ("offered", "accepted", "finished"):
                        continue
                    items.append(
                        ReviewItem(
                            item=row.request_id,
                            title=row.title,
                            due_ms=row.due_ms,
                            received=source == other,
                            state=state,
                            revision=version,
                        )
                    )
        groups.append(
            ReviewGroup(
                relation=relation,
                family=p.family_id,
                ended=ended,
                transferable=allowed,
                remaining=str(note.remaining) if note else "",
                items=items,
            )
        )
    if body:
        changed()
    return SharedReview(groups=groups)


@router.get("/review", operation_id="sharedReview")
def read_review(current: Current, db: DB) -> SharedReview:
    return inspect(db, current[2].person_id)


@router.post("/review", operation_id="decideReview")
def decide_review(body: SharedDecision, current: Current, db: DB) -> SharedReview:
    me = current[2].person_id
    inspect(db, me, body)
    db.commit()
    return inspect(db, me)
