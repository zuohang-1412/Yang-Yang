from datetime import date
from uuid import UUID

from fastapi import HTTPException
from pydantic import Field, field_validator
from sqlalchemy import BigInteger, CheckConstraint, ForeignKey, ForeignKeyConstraint, func, select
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


class Outbound(Base):
    __tablename__ = "medicine_outbounds"
    __table_args__ = (
        ForeignKeyConstraint(
            ["owner", "batch"], ["medicine_intakes.owner", "medicine_intakes.request"]
        ),
        CheckConstraint("amount > 0 AND amount <= before"),
    )
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    request: Mapped[UUID] = mapped_column(primary_key=True)
    batch: Mapped[UUID]
    amount: Mapped[int] = mapped_column(BigInteger)
    before: Mapped[int] = mapped_column(BigInteger)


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
    thousandths: int = Field(strict=True, ge=0, le=999999999999)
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


class MedicineOutbound(CabinetKey):
    version: int
    request: UUID
    batch: UUID
    unit: str
    amount: int = Field(strict=True, gt=0, le=999999999999)
    before: int = Field(strict=True, gt=0, le=999999999999)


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
        if not b.thousandths or (b.unit not in ("克", "毫升") and b.thousandths % 1000):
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
        # 家庭行锁覆盖核权、读取流水、比较确认时余量和追加流水。
        totals = dict(
            db.execute(
                select(Outbound.batch, func.sum(Outbound.amount))
                .where(Outbound.owner == owner)
                .group_by(Outbound.batch)
            ).all()
        )
        for item in items:
            item.thousandths -= int(totals.get(item.request, 0))
    if isinstance(body, MedicineOutbound):
        if not enabled or version != body.version:
            raise denied
        target = next((i for i in items if i.request == body.batch), None)
        if not target or body.unit != target.unit:
            raise denied
        if target.unit not in ("克", "毫升") and body.amount % 1000:
            raise HTTPException(422, "invalid_quantity")
        old = db.get(Outbound, (owner, body.request))
        if old:
            if (old.batch, old.amount, old.before) != (body.batch, body.amount, body.before):
                raise HTTPException(409, "outbound_conflict")
        else:
            if target.thousandths != body.before or body.amount > target.thousandths:
                raise HTTPException(409, "outbound_conflict")
            db.add(
                Outbound(
                    owner=owner,
                    request=body.request,
                    batch=body.batch,
                    amount=body.amount,
                    before=body.before,
                )
            )
            target.thousandths -= body.amount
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


@router.post("/medicine/outbound", operation_id="medicineOutbound")
def outbound(body: MedicineOutbound, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db)
