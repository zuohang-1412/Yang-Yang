"""Private opening snapshots. No ledger or household references."""

from base64 import b64decode
from io import BytesIO
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from PIL import Image
from pydantic import Field, field_validator
from sqlalchemy import JSON, ForeignKey, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base

from .api import DB, Current, lock_self
from .schema import Model, Problem

router = APIRouter(prefix="/v1/me/cards", responses={422: {"model": Problem}})


class Opening(Base):
    __tablename__ = "card_openings"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    card: Mapped[UUID] = mapped_column(primary_key=True)
    snapshot: Mapped[dict] = mapped_column(JSON)


class CardOpening(Model):
    card: UUID
    name: str = Field(max_length=48)
    merchant: str = Field(max_length=48)
    barcode: str = Field(max_length=128)
    face: str = Field(max_length=700000)
    amount: int = Field(strict=True, ge=0, le=2147483647)
    unit: Literal["cent", "visit"]
    form: Literal["实体", "虚拟", "礼品"]

    @field_validator("name", "merchant", "barcode")
    @classmethod
    def label(cls, value, info):
        if (info.field_name != "barcode" and not value.strip()) or not value.isprintable():
            raise ValueError
        return value.strip()

    @field_validator("face")
    @classmethod
    def photo(cls, value):
        if value:
            try:
                with Image.open(
                    BytesIO(b64decode(value, validate=True)), formats=["PNG", "JPEG"]
                ) as image:
                    if max(image.size) > 2048 or image.is_animated:
                        raise ValueError
                    image.load()
            except (OSError, SyntaxError, Image.DecompressionBombError, OverflowError) as exc:
                raise ValueError from exc
        return value


class CardShelf(Model):
    items: list[CardOpening]


@router.get("", operation_id="myCards")
def cards(current: Current, db: DB) -> CardShelf:
    return CardShelf(
        items=list(
            db.scalars(
                select(Opening.snapshot)
                .where(Opening.owner == current[1].account_id)
                .order_by(Opening.card)
            )
        )
    )


@router.post("", operation_id="openCard", status_code=204)
def save(body: CardOpening, current: Current, db: DB):
    account, _ = lock_self(db, current)
    row = db.get(Opening, (account.account_id, body.card))
    snapshot = body.model_dump(mode="json")
    if row is None:
        db.add(Opening(owner=account.account_id, card=body.card, snapshot=snapshot))
    elif row.snapshot != snapshot:
        raise HTTPException(409, "card_conflict")
    db.commit()


class CardReference(Model):
    card: UUID


@router.post("/clear-code", operation_id="clearCardCode", status_code=204)
def clear(body: CardReference, current: Current, db: DB):
    account, _ = lock_self(db, current)
    row = db.get(Opening, (account.account_id, body.card))
    if row:
        row.snapshot = row.snapshot | {"barcode": ""}
    db.commit()
