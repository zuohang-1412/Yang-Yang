from datetime import date, timedelta, timezone
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import defer

from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

from .models import CoupleGrant, CoupleWish, MonthlyEvent
from .photos import PhotoScope, couple_scope, readable, targets
from .questions import PROMPTS, context, wish_title

router = APIRouter(
    prefix="/v1/questions", responses={n: {"model": Problem} for n in (401, 403, 409, 422)}
)
BEIJING = timezone(timedelta(hours=8))


class MonthlyRequest(PhotoScope):
    relation: UUID
    month: str = Field(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")
    action: Literal["list", "agree", "cancel", "preview", "export"]
    source: str = Field(max_length=180)
    revision: int


class MonthlyItem(Model):
    source: str
    revision: int
    label: str
    mine: bool
    included: bool


class MonthlyBoard(Model):
    items: list[MonthlyItem]
    month: str


def candidates(db, request, body, current, relation, actor, peer):
    for w in db.scalars(
        select(CoupleWish).where(
            CoupleWish.relation == relation, CoupleWish.done.startswith(body.month + "-")
        )
    ):
        if {actor, peer} == {w.author, w.peer}:
            key = f"{w.done}/wish/{w.ref}/{sha256(w.sealed).hexdigest()}"
            yield key, f"{w.done} · 实现心愿 · {wish_title(request, w)}"
    # The existing couple album has narrower eligibility than questions.
    try:
        people, pair, directions = couple_scope(body, current, db)
    except HTTPException as exc:
        if exc.detail == "membership_required":
            return
        raise
    if not pair or pair.invitation_id != relation:
        raise HTTPException(403, "partner_unavailable")
    devices = {(t.member, t.target) for t in targets(db, {k: people[k] for k in directions})}
    for g in db.scalars(
        select(CoupleGrant)
        .options(defer(CoupleGrant.preview))
        .where(
            CoupleGrant.family == body.family,
            CoupleGrant.relation == relation,
            CoupleGrant.access == "preview",
        )
    ):
        if (
            not g.shared_at
            or directions.get(g.sender) != g.recipient
            or (g.recipient, g.target) not in devices
            or (g.recipient == body.member and g.target != current[0].scope_id)
            or not readable(db, g, people)
        ):
            continue
        day = g.shared_at.astimezone(BEIJING).date().isoformat()
        if day[:7] == body.month:
            key = f"{day}/photo/{g.asset}/{g.version}/{g.digest}"
            yield key, f"{day} · 分享合影 · {str(g.asset)[:8]}"


@router.post("/monthly", operation_id="monthlyReport")
def monthly(
    body: MonthlyRequest, current: Current, db: DB, request: Request, response: Response
) -> MonthlyBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, peer, mine, other = context(body, current, db)
    if body.relation != relation:
        raise HTTPException(403, "partner_unavailable")
    # The family lock in context serializes decisions with each other and skips.
    choices = {}
    for e in db.scalars(
        select(MonthlyEvent)
        .where(
            MonthlyEvent.relation == relation,
            MonthlyEvent.source.startswith(body.month + "-"),
            MonthlyEvent.event.in_(("agree", "cancel")),
        )
        .order_by(MonthlyEvent.id)
    ):
        choices.setdefault(e.source, {})[e.actor] = e
    labels = dict(candidates(db, request, body, current, relation, actor, peer))

    def included(votes):
        return all(a in votes and votes[a].event == "agree" for a in (actor, peer))

    if day[:7] == body.month and mine and mine.answer and other and other.answer:
        prompt = PROMPTS[date.fromisoformat(day).weekday()]
        labels[f"{day}/question/{prompt}"] = f"{day} · 共同作答 · {prompt}"
    for key, votes in choices.items():
        if key[10:].startswith("/question/") and key[:10] < day and included(votes):
            labels[key] = f"{key[:10]} · 共同作答 · {key.split('/', 2)[2]}"

    def record(source, event):
        row = MonthlyEvent(relation=relation, actor=actor, source=source, event=event)
        db.add(row)
        db.flush()
        return row

    if body.action in ("agree", "cancel"):
        votes = choices.setdefault(body.source, {})
        previous = votes.get(actor)
        if body.source not in labels or body.revision != (previous.id if previous else 0):
            raise HTTPException(409, "source_changed")
        votes[actor] = record(body.source, body.action)
        if "/question/" in body.source and body.source[:10] < day and not included(votes):
            del labels[body.source]
    items = []
    for key, label in sorted(labels.items()):
        votes = choices.get(key, {})
        own = votes.get(actor)
        shared = included(votes)
        if body.action in ("preview", "export"):
            if not shared:
                continue
            record(key, body.action)
        items.append(
            MonthlyItem(
                source=key,
                revision=own.id if own else 0,
                label=label,
                mine=bool(own and own.event == "agree"),
                included=shared,
            )
        )
    if body.action in ("preview", "export") and not items:
        record(body.month, body.action)
    db.commit()
    return MonthlyBoard(month=body.month, items=items)
