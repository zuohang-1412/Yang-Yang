"""Fictional intake only. No evidence upload, delivery or identity mutation."""

import os
from datetime import UTC, datetime, timedelta
from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException, Response
from sqlalchemy import JSON, func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.eligibility import independent_adults
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .gift_api import locked_roster
from .oral_history import require


class ReviewCase(Base):
    __tablename__ = "legacy_review"
    ref: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family: Mapped[UUID]
    subject: Mapped[UUID]
    owner: Mapped[UUID]
    applicant: Mapped[UUID]
    account: Mapped[UUID]
    category: Mapped[str]
    history: Mapped[list] = mapped_column(JSON)


class Intake(Model):
    family: UUID
    subject: UUID
    expected: str
    action: Literal["apply", "correct", "object", "appeal", "list"]
    revision: int
    nonce: UUID
    category: Literal["", "other"] = ""


class DrillReceipt(Model):
    state: str
    revision: int


def enabled():
    if os.getenv("YY_REVIEW_DRILL") != "1" or os.getenv("YY_ENV") not in ("development", "test"):
        raise HTTPException(403, "演练未开放")


def expired(row):
    return datetime.now(UTC) >= datetime.fromisoformat(
        next(h["at"] for h in reversed(row.history) if h["action"] == "apply")
    ) + timedelta(days=7)


def serialize(db, owner):
    # Serialize holds independently of the family in which they were filed.
    db.execute(select(func.pg_advisory_xact_lock(owner.int >> 65)))


def participant(db, member):
    require(member)
    p = db.get(Person, member.person_id, with_for_update={"read": True}, populate_existing=True)
    require(p.account_id and independent_adults(db, p))
    a = db.get(Account, p.account_id, populate_existing=True)
    require(a.active and a.password_hash)
    return p, a


@router.post("/legacy-review", operation_id="legacyReview")
def intake(body: Intake, current: Current, db: DB, response: Response) -> DrillReceipt:
    enabled()
    check_device(current, response)
    _, members, me = locked_roster(db, body.family, current)
    _, a = participant(db, me)
    person, b = participant(db, members.get(body.subject))
    serialize(db, b.account_id)
    require(a.account_id != b.account_id and body.expected == f"{person.nickname} · {b.public_id}")
    key = {
        "family": body.family,
        "subject": body.subject,
        "owner": b.account_id,
        "applicant": me.member_ref,
        "account": a.account_id,
        "category": body.category,
    }
    row = db.scalar(select(ReviewCase).filter_by(**key).with_for_update())
    history = row.history if row else []
    version = len(history)
    state = history[-1]["state"] if history else "new"
    if row and expired(row):
        state = "expired"
    if body.action == "list":
        return DrillReceipt(state=state, revision=version)
    if history and history[-1].get("nonce") == str(body.nonce):
        require(
            body.action == history[-1]["action"]
            and body.revision == version - 1
            and state != "expired"
        )
        return DrillReceipt(state=state, revision=version)
    require(
        body.revision == version and not any(h.get("nonce") == str(body.nonce) for h in history)
    )
    allowed = {
        "apply": ("new", "expired"),
        "correct": ("incomplete", "supplement"),
        "object": ("incomplete", "pending", "reviewed", "appealed", "supplement"),
        "appeal": ("disputed", "reviewed", "supplement"),
    }
    require(state in allowed[body.action])
    state = {
        "apply": "incomplete",
        "correct": "pending",
        "object": "disputed",
        "appeal": "appealed",
    }[body.action]
    if not row:
        row = ReviewCase(**key)
        db.add(row)
    row.history = history + [
        {
            "at": datetime.now(UTC).isoformat(),
            "action": body.action,
            "nonce": str(body.nonce),
            "state": state,
        }
    ]
    db.commit()
    return DrillReceipt(state=state, revision=version + 1)
