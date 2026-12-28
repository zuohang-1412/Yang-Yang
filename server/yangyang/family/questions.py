import hmac
import os
from datetime import date, datetime, timedelta, timezone
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import delete, select

from yangyang.children.eligibility import independent_adults
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import DailyChoice, Family, Invitation, Membership, Partnership, QuestionAccess
from .photos import PhotoScope

router = APIRouter(
    prefix="/v1/questions", responses={n: {"model": Problem} for n in (401, 403, 409, 422)}
)
PROMPTS = (
    "今天有什么小事让你笑了？",
    "下次散步，你想和我去哪儿？",
    "最近哪一刻，你觉得被理解了？",
    "如果明天多出一小时，你想怎么过？",
    "今天想和我分享哪一种味道？",
    "最近有什么事想让我搭把手？",
    "下个周末，你想一起试试什么？",
)


def today():
    return datetime.now(timezone(timedelta(hours=8))).date().isoformat()


class QuestionBoard(Model):
    day: str
    relation: UUID
    prompt: str
    mine: str
    peer: str
    skipped: bool


class QuestionChoice(PhotoScope):
    relation: UUID
    day: str
    action: Literal["answer", "skip"]
    answer: str = Field(max_length=300)


def context(body, current, db):
    account, me = lock_self(db, current)
    denied = HTTPException(403, "partner_unavailable")
    # Serialize with partner withdrawal and the other participant's choice.
    db.get(Family, body.family, with_for_update=True)
    actor = db.get(Membership, (body.family, me.person_id))
    if not current[0].trusted or not actor or actor.member_ref != body.member:
        raise denied
    pair = db.scalar(
        select(Partnership).where(
            Partnership.family_id == body.family,
            (Partnership.first_id == me.person_id) | (Partnership.second_id == me.person_id),
            Partnership.ended_at.is_(None),
            Partnership.first_stopped.is_(None),
            Partnership.second_stopped.is_(None),
        )
    )
    if not pair:
        raise denied
    peer_id = pair.second_id if pair.first_id == me.person_id else pair.first_id
    peer = db.get(Person, peer_id)
    partner = db.get(Membership, (body.family, peer_id))
    invite = db.get(Invitation, pair.invitation_id)
    if (
        not partner
        or not peer.account_id
        or not db.get(Account, peer.account_id).active
        or invite.status != "accepted"
        or {invite.sender_id, invite.recipient_id} != {account.account_id, peer.account_id}
        or not independent_adults(db, me, peer)
    ):
        raise denied
    day = today()
    relation = pair.invitation_id
    db.execute(delete(DailyChoice).where(DailyChoice.relation == relation, DailyChoice.day < day))
    mine = db.get(DailyChoice, (relation, day, actor.member_ref))
    other = db.get(DailyChoice, (relation, day, partner.member_ref))
    for row, author, recipient in (
        (mine, account.account_id, peer.account_id),
        (other, peer.account_id, account.account_id),
    ):
        if row and (row.author, row.recipient) != (author, recipient):
            raise denied
    return relation, day, account.account_id, peer.account_id, mine, other


def cipher(request):
    return AESGCM(hmac.digest(request.app.state.key, b"daily-question-v1", "sha256"))


def aad(row):
    return f"{row.relation}/{row.day}/{row.member}/{row.author}/{row.recipient}".encode()


def reveal(request, row):
    return cipher(request).decrypt(row.answer[:12], row.answer[12:], aad(row)).decode()


@router.post("", operation_id="dailyQuestion")
def read_question(
    body: PhotoScope, current: Current, db: DB, request: Request, response: Response
) -> QuestionBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, _, mine, other = context(body, current, db)
    own = reveal(request, mine) if mine and mine.answer else ""
    shared = reveal(request, other) if own and other and other.answer else ""
    board = QuestionBoard(
        day=day,
        relation=relation,
        prompt=PROMPTS[date.fromisoformat(day).weekday()],
        mine=own,
        peer=shared,
        skipped=mine is not None and not mine.answer,
    )
    if own:
        db.add(
            QuestionAccess(
                relation=relation, day=day, actor=actor, action="reveal" if shared else "self"
            )
        )
    db.commit()
    return board


class ChoiceReceipt(Model):
    saved: bool


@router.post("/choose", operation_id="chooseQuestion")
def choose_question(
    body: QuestionChoice, current: Current, db: DB, request: Request
) -> ChoiceReceipt:
    relation, day, actor, peer, row, _ = context(body, current, db)
    if body.relation != relation:
        raise HTTPException(403, "partner_unavailable")
    if body.day != day:
        raise HTTPException(409, "question_changed")
    answer = body.answer.strip()
    if (body.action == "answer") != bool(answer) or "\x00" in answer:
        raise HTTPException(422, "invalid_answer")

    if row is None:
        row = DailyChoice(
            relation=relation, day=day, member=body.member, author=actor, recipient=peer, answer=b""
        )
        db.add(row)
        if answer:
            nonce = os.urandom(12)
            row.answer = nonce + cipher(request).encrypt(nonce, answer.encode(), aad(row))
    elif answer:
        if not row.answer or reveal(request, row) != answer:
            raise HTTPException(409, "question_changed")
    else:
        row.answer = b""
    db.add(QuestionAccess(relation=relation, day=day, actor=actor, action=body.action))
    db.commit()
    return ChoiceReceipt(saved=True)
