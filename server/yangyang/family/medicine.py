from datetime import date
from uuid import UUID

from fastapi import HTTPException
from pydantic import Field, field_validator
from sqlalchemy import ForeignKey, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model

from .admin import adult
from .api import router
from .models import Family, Membership


class CabinetAccess(Base):
    __tablename__ = "cabinet_access"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("memberships.member_ref", ondelete="CASCADE"), primary_key=True
    )
    scope: Mapped[UUID] = mapped_column(primary_key=True)
    version: Mapped[int]
    roster: Mapped[int]
    enabled: Mapped[bool]


class Intake(Base):
    __tablename__ = "medicine_intakes"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    request: Mapped[UUID] = mapped_column(primary_key=True)
    payload: Mapped[str]


class CabinetKey(Model):
    family: UUID
    actor: str
    roster: int


class CabinetChange(CabinetKey):
    version: int
    enabled: bool


class MedicineBatch(Model):
    request: UUID
    name: str = Field(max_length=80)
    specification: str = Field(max_length=80)
    lot: str = Field(max_length=64)
    location: str = Field(max_length=80)
    unit: str = Field(pattern="^(片|粒|袋|支|瓶|盒|克|毫升)$")
    thousandths: int = Field(strict=True, gt=0, le=999999999999)
    expiry: str = Field(max_length=10)

    @field_validator("name", "specification", "lot", "location")
    @classmethod
    def clean(cls, value):
        if not value.strip() or not value.isprintable():
            raise ValueError("请核对包装")
        return value.strip()

    @field_validator("expiry")
    @classmethod
    def day(cls, value):
        if value and date.fromisoformat(value).isoformat() != value:
            raise ValueError("请核对日期")
        return value


class MedicineEntry(CabinetKey):
    version: int
    batch: MedicineBatch


class CabinetBoard(Model):
    version: int
    enabled: bool
    items: list[MedicineBatch]


def cabinet(body, current, db):
    session, account, person = current
    denied = HTTPException(409, "cabinet_unavailable")
    if not session.trusted or body.actor != account.public_id:
        raise denied
    family = db.get(Family, body.family, with_for_update=True)
    member = db.get(Membership, (body.family, person.person_id), with_for_update=True)
    if not member or not adult(db, member) or family.roster_version != body.roster:
        raise denied
    owner = member.member_ref
    grant = db.get(CabinetAccess, (owner, session.scope_id))
    version = grant.version if grant else 0
    enabled = bool(grant and grant.enabled and grant.roster == body.roster)
    if isinstance(body, CabinetChange):
        if body.version != version:
            raise denied
        version += 1
        enabled = body.enabled
        db.merge(
            CabinetAccess(
                owner=owner,
                scope=session.scope_id,
                version=version,
                enabled=enabled,
                roster=body.roster,
            )
        )
    if isinstance(body, MedicineEntry):
        if not enabled or version != body.version:
            raise denied
        b = body.batch
        if b.unit not in ("克", "毫升") and b.thousandths % 1000:
            raise HTTPException(422, "invalid_quantity")
        old = db.get(Intake, (owner, b.request))
        payload = b.model_dump_json()
        if old and old.payload != payload:
            raise HTTPException(409, "intake_conflict")
        if not old:
            db.add(Intake(owner=owner, request=b.request, payload=payload))
            db.flush()
    items = []
    if enabled:
        rows = db.scalars(
            select(Intake.payload).where(Intake.owner == owner).order_by(Intake.request)
        )
        items = [MedicineBatch.model_validate_json(row) for row in rows]
    db.commit()
    return CabinetBoard(version=version, enabled=enabled, items=items)


@router.post("/medicine/check", operation_id="checkCabinet")
def check_cabinet(body: CabinetKey, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db)


@router.post("/medicine/access", operation_id="changeCabinet")
def change_cabinet(body: CabinetChange, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db)


@router.post("/medicine/intake", operation_id="medicineIntake")
def intake(body: MedicineEntry, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db)
