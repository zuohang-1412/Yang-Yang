"""Fictional intake only. No evidence upload, delivery or identity mutation."""

import base64
import hashlib
import hmac
import json
import os
from datetime import UTC, datetime, timedelta
from typing import Literal
from uuid import UUID, uuid4

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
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


class LegacyCopy(Base):
    __tablename__ = "legacy_copy"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    account: Mapped[UUID] = mapped_column(primary_key=True)
    item: Mapped[str] = mapped_column(primary_key=True)
    payload: Mapped[bytes]
    stamp: Mapped[str]
    receipt: Mapped[UUID] = mapped_column(default=uuid4)


class LegacyCopyRequest(Model):
    family: UUID
    subject: UUID
    expected: str
    revision: int
    item: str = ""


class CopyEntry(Model):
    item: str
    missing: bool
    received: bool


class CopyResult(Model):
    items: list[CopyEntry]
    receipt: str
    value: str
    kind: str


def original(db, row, item, key, scope, source):
    from .gift_api import checked_entries, pages_for
    from .oral_history import OralHistory, validate_audio
    from .review_desk import sources

    if len(item) != 36:
        cipher = AESGCM(hmac.digest(key, b"gift-preview-v1", "sha256"))
        for invite in sources(db, row, item, source[0]):
            try:
                items = checked_entries(db, scope, invite)
                for page in pages_for(db, scope, invite, items, cipher):
                    if page.digest != item:
                        continue
                    raw = (
                        base64.b64decode(page.value, validate=True)
                        if page.kind in ("语音", "视频", "影像")
                        else page.value.encode()
                    )
                    if hashlib.sha256(raw).hexdigest() == item:
                        return [page.kind, page.value]
            except (InvalidTag, ValueError, KeyError, TypeError, HTTPException):
                continue
        return None
    clip = db.get(OralHistory, (UUID(item), row.family))
    cipher = AESGCM(hmac.digest(key, b"oral-history-v1", "sha256"))
    aad = b"".join(
        v.bytes
        for v in (clip.family, clip.ref, clip.speaker, clip.editor, clip.owner, clip.organizer)
    )
    try:
        data = json.loads(cipher.decrypt(clip.payload[:12], clip.payload[12:], aad))
        return ["录音", validate_audio(data["audio"])]
    except (InvalidTag, ValueError, KeyError, TypeError, HTTPException):
        return None


@router.post("/legacy-copy", operation_id="legacyCopy")
def legacy_copy(
    body: LegacyCopyRequest, current: Current, db: DB, request: Request, response: Response
) -> CopyResult:
    from .review_desk import snapshot_for

    enabled()
    check_device(current, response)
    response.headers["Cache-Control"] = "no-store"
    scope = locked_roster(db, body.family, current)
    _, members, me = scope
    _, a = participant(db, me)
    person, b = participant(db, members.get(body.subject))
    require(a.account_id != b.account_id and body.expected == f"{person.nickname} · {b.public_id}")
    serialize(db, b.account_id)
    row = db.scalar(
        select(ReviewCase)
        .filter_by(
            family=body.family,
            subject=body.subject,
            owner=b.account_id,
            applicant=me.member_ref,
            account=a.account_id,
            category="",
        )
        .with_for_update()
    )
    require(row and len(row.history) == body.revision)
    snapshot = snapshot_for(db, row.ref, claiming=True)
    decision = row.history[-1]
    require(not snapshot["held"] and decision.get("stamp") == snapshot["stamp"])
    result = CopyResult(items=[], receipt="", value="", kind="")
    key = request.app.state.key
    cipher = AESGCM(hmac.digest(key, b"legacy-copy-v1", "sha256"))
    versions = {k: v for k, _, _, v in snapshot["items"]}
    for entry in decision["items"]:
        item = entry["item"]
        if entry.get("missing") and not body.item:
            # Never disclose local file fingerprints to the recipient.
            from uuid import uuid5

            result.items.append(
                CopyEntry(item=str(uuid5(row.ref, item)), missing=True, received=False)
            )
        if not entry["eligible"] or (body.item and item != body.item):
            continue
        value = original(db, row, item, key, scope, versions[item])
        record = db.get(LegacyCopy, (row.owner, row.account, item))
        if body.item:
            require(value)
            if not record:
                record = LegacyCopy(
                    owner=row.owner,
                    account=row.account,
                    item=item,
                    stamp=decision["stamp"],
                    receipt=uuid4(),
                )
                nonce = os.urandom(12)
                record.payload = nonce + cipher.encrypt(
                    nonce, json.dumps(value).encode(), binding(record)
                )
                db.add(record)
            try:
                saved = json.loads(
                    cipher.decrypt(record.payload[:12], record.payload[12:], binding(record))
                )
            except (InvalidTag, ValueError):
                require(False)
            require(saved == value)
            result.receipt = str(record.receipt)
            result.kind, result.value = saved
        result.items.append(CopyEntry(item=item, missing=not value, received=bool(record)))
    require(not body.item or result.receipt)
    db.commit()
    return result


def binding(record):
    return json.dumps(
        [str(record.owner), str(record.account), record.item, str(record.receipt), record.stamp]
    ).encode()
