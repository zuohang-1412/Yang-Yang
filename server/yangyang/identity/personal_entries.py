"""Private letters and anniversary settings for the signed-in account."""

import json
from datetime import UTC, date, datetime, time
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import BigInteger, ForeignKey, String, Text, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base

from .api import DB, Current, lock_self
from .schema import Model, Problem

router = APIRouter(prefix="/v1/me", responses={422: {"model": Problem}})

LetterState = Literal["sealed", "opened", "withdrawn"]


class PrivateLetter(Base):
    __tablename__ = "private_letters"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    letter: Mapped[UUID] = mapped_column(primary_key=True)
    day: Mapped[str] = mapped_column(String(10))
    opens_ms: Mapped[int] = mapped_column(BigInteger)
    state: Mapped[str] = mapped_column(String(9))
    body: Mapped[str] = mapped_column(Text)
    version: Mapped[int]
    number: Mapped[int]


class LetterInfo(Model):
    letter: UUID
    day: str
    opens_ms: int
    state: LetterState
    version: int


class LetterList(Model):
    items: list[LetterInfo]


class LegacyLetter(Model):
    letter: UUID
    day: str
    opens_ms: int
    state: LetterState
    body: str = Field(max_length=1000)


class ImportLetters(Model):
    items: list[LegacyLetter] = Field(min_length=1, max_length=100)


class LetterCommand(Model):
    action: Literal["seal", "reschedule", "open", "withdraw"]
    letter: UUID
    version: int = Field(ge=0)
    day: str
    opens_ms: int
    body: str = Field(max_length=1000)


class LetterResult(Model):
    item: LetterInfo
    body: str


def letter_info(row: PrivateLetter) -> LetterInfo:
    return LetterInfo(
        letter=row.letter, day=row.day, opens_ms=row.opens_ms, state=row.state, version=row.version
    )


def validate_day(day: str, opens_ms: int) -> None:
    try:
        parsed = date.fromisoformat(day)
        if parsed.isoformat() != day:
            raise ValueError()
        midnight = datetime.combine(parsed, time(), UTC)
        if abs(int(midnight.timestamp() * 1000) - opens_ms) > 14 * 60 * 60 * 1000:
            raise ValueError()
    except (ValueError, OverflowError):
        raise HTTPException(422, "invalid_date") from None


def next_number(db, owner):
    highest = db.scalar(
        select(PrivateLetter.number)
        .where(PrivateLetter.owner == owner)
        .order_by(PrivateLetter.number.desc())
        .limit(1)
    )
    return (highest or 0) + 1


@router.get("/letters", operation_id="privateLetters")
def letter_list(current: Current, db: DB) -> LetterList:
    rows = db.scalars(
        select(PrivateLetter)
        .where(PrivateLetter.owner == current[1].account_id)
        .order_by(PrivateLetter.number)
    )
    return LetterList(items=[letter_info(row) for row in rows])


@router.post("/letters/import", operation_id="importPrivateLetters", status_code=204)
def import_letters(body: ImportLetters, current: Current, db: DB):
    account, _ = lock_self(db, current)
    owner = account.account_id
    number = next_number(db, owner)
    seen = set()
    for item in body.items:
        if item.letter in seen or db.get(PrivateLetter, (owner, item.letter)) is not None:
            continue
        seen.add(item.letter)
        validate_day(item.day, item.opens_ms)
        if item.state != "withdrawn" and not item.body.strip():
            raise HTTPException(422, "invalid_letter")
        db.add(
            PrivateLetter(
                owner=owner,
                letter=item.letter,
                day=item.day,
                opens_ms=item.opens_ms,
                state=item.state,
                body="" if item.state == "withdrawn" else item.body,
                version=1,
                number=number,
            )
        )
        number += 1
    db.commit()


@router.post("/letters", operation_id="changePrivateLetter")
def change_letter(command: LetterCommand, current: Current, db: DB) -> LetterResult:
    account, _ = lock_self(db, current)
    owner = account.account_id
    row = db.get(PrivateLetter, (owner, command.letter))
    now_ms = int(datetime.now(UTC).timestamp() * 1000)
    action = command.action
    if action == "seal":
        if row is not None:
            if (
                row.state == "sealed"
                and row.body == command.body.strip()
                and row.day == command.day
                and row.opens_ms == command.opens_ms
            ):
                return LetterResult(item=letter_info(row), body="")
            raise HTTPException(409, "record_changed")
        validate_day(command.day, command.opens_ms)
        if command.opens_ms <= now_ms or not command.body.strip() or command.version != 0:
            raise HTTPException(422, "invalid_letter")
        row = PrivateLetter(
            owner=owner,
            letter=command.letter,
            day=command.day,
            opens_ms=command.opens_ms,
            state="sealed",
            body=command.body.strip(),
            version=1,
            number=next_number(db, owner),
        )
        db.add(row)
    elif row is None:
        raise HTTPException(404, "record_missing")
    elif action == "open" and row.state == "opened":
        return LetterResult(item=letter_info(row), body=row.body)
    elif action == "withdraw" and row.state == "withdrawn":
        return LetterResult(item=letter_info(row), body="")
    else:
        if row.version != command.version or row.state != "sealed":
            raise HTTPException(409, "record_changed")
        if action == "open":
            if row.opens_ms > now_ms:
                raise HTTPException(409, "letter_not_due")
            row.state = "opened"
        elif action == "withdraw":
            row.state = "withdrawn"
            row.body = ""
        else:
            validate_day(command.day, command.opens_ms)
            if command.opens_ms <= now_ms:
                raise HTTPException(422, "invalid_date")
            row.day = command.day
            row.opens_ms = command.opens_ms
        row.version += 1
    result = LetterResult(item=letter_info(row), body=row.body if action == "open" else "")
    db.commit()
    return result


class PrivateAnniversaries(Base):
    __tablename__ = "private_anniversaries"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    version: Mapped[int]
    payload: Mapped[str] = mapped_column(Text)
    deleted: Mapped[str] = mapped_column(Text)


class AnniversaryState(Model):
    version: int = Field(ge=0)
    payload: str = Field(max_length=500_000)


def anniversary_state(row: PrivateAnniversaries | None) -> AnniversaryState:
    return (
        AnniversaryState(version=row.version, payload=row.payload)
        if row
        else AnniversaryState(version=0, payload='{"past":{},"seen":[],"extra":[]}')
    )


def read_anniversaries(value):
    try:
        data = json.loads(value)
        if not isinstance(data, dict):
            raise TypeError()
        if not isinstance(data["past"], dict) or not isinstance(data["seen"], list):
            raise TypeError()
        if not all(isinstance(item, str) for item in data["seen"]):
            raise TypeError()
        if not all(
            isinstance(item, dict) and isinstance(item["id"], str) for item in data.get("extra", [])
        ):
            raise TypeError()
        return data
    except (ValueError, KeyError, TypeError):
        raise HTTPException(422, "invalid_anniversary") from None


def anniversary_ids(data):
    return (
        {f"extra:{row['id']}" for row in data.get("extra", [])}
        | {f"past:{key}" for key in data["past"]}
        | {key for key in ("相识", "领证", "pending.相识", "pending.领证") if data.get(key)}
    )


@router.get("/anniversaries", operation_id="privateAnniversaries")
def list_anniversaries(current: Current, db: DB) -> AnniversaryState:
    return anniversary_state(db.get(PrivateAnniversaries, current[1].account_id))


@router.put("/anniversaries", operation_id="writePrivateAnniversaries")
def write_anniversaries(body: AnniversaryState, current: Current, db: DB) -> AnniversaryState:
    account, _ = lock_self(db, current)
    owner = account.account_id
    row = db.get(PrivateAnniversaries, owner)
    data = read_anniversaries(body.payload)
    if row is None:
        if body.version != 0:
            raise HTTPException(409, "record_changed")
        row = PrivateAnniversaries(owner=owner, version=1, payload=body.payload, deleted="[]")
        db.add(row)
    else:
        previous = json.loads(row.payload)
        if previous == data:
            return anniversary_state(row)
        if body.version != row.version:
            raise HTTPException(409, "record_changed")
        deleted = set(json.loads(row.deleted))
        deleted.update(anniversary_ids(previous) - anniversary_ids(data))
        row.deleted = json.dumps(sorted(deleted))
        row.payload = body.payload
        row.version += 1
    result = anniversary_state(row)
    db.commit()
    return result


@router.post("/anniversaries/import", operation_id="importPrivateAnniversaries")
def import_anniversaries(body: AnniversaryState, current: Current, db: DB) -> AnniversaryState:
    account, _ = lock_self(db, current)
    owner = account.account_id
    row = db.get(PrivateAnniversaries, owner)
    old = read_anniversaries(body.payload)
    if row is None:
        row = PrivateAnniversaries(owner=owner, version=1, payload=body.payload, deleted="[]")
        db.add(row)
    else:
        deleted = set(json.loads(row.deleted))
        data = json.loads(row.payload)
        previous = json.loads(row.payload)
        known = anniversary_ids(data) | deleted
        for item in old.get("extra", []):
            key = f"extra:{item['id']}"
            if key not in known:
                data.setdefault("extra", []).append(item)
                known.add(key)
        for key, memory in old["past"].items():
            if f"past:{key}" not in known:
                data["past"][key] = memory
        for key in ("相识", "领证"):
            if old.get(key) and key not in known and old.get(f"relation.{key}") not in data["seen"]:
                for field in (key, f"title.{key}", f"lead.{key}", f"relation.{key}"):
                    if field in old:
                        data[field] = old[field]
            pending = f"pending.{key}"
            if old.get(pending) and pending not in known and not data.get(key):
                data[pending] = old[pending]
        data["seen"] = list(dict.fromkeys([*data["seen"], *old["seen"]]))
        if data != previous:
            row.payload = json.dumps(data, ensure_ascii=False)
            row.version += 1
    result = anniversary_state(row)
    db.commit()
    return result
