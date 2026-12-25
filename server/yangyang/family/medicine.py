from datetime import date
from hashlib import sha256
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from pydantic import Field, field_validator
from sqlalchemy import (
    BigInteger,
    CheckConstraint,
    ForeignKey,
    ForeignKeyConstraint,
    UniqueConstraint,
    delete,
    func,
    select,
)
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, DeviceSession, Person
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


class MedicineLink(Base):
    __tablename__ = "medicine_links"
    __table_args__ = (
        ForeignKeyConstraint(
            ["owner", "request"], ["medicine_outbounds.owner", "medicine_outbounds.request"]
        ),
    )
    record: Mapped[UUID] = mapped_column(primary_key=True)
    revision: Mapped[int] = mapped_column(primary_key=True)
    owner: Mapped[UUID]
    subject: Mapped[str]
    request: Mapped[UUID]
    action: Mapped[str]


class LinkScope(CabinetKey):
    version: int
    record: UUID
    target: str = Field(max_length=120)


class LinkChange(LinkScope):
    action: str = Field(pattern="^(new|reuse|detach)$")
    revision: int = Field(ge=0)
    request: UUID
    batch: UUID
    unit: str
    amount: int = Field(strict=True, gt=0, le=999999999999)
    before: int = Field(strict=True, gt=0, le=999999999999)


class StockReceipt(Model):
    request: UUID
    batch: UUID
    amount: int
    before: int


class LinkEvent(Model):
    action: str
    request: UUID


class LinkBoard(Model):
    items: list[MedicineBatch]
    receipts: list[StockReceipt]
    events: list[LinkEvent]


def link_board(db, body, owner, items, denied):
    subject = sha256(body.target.encode()).hexdigest()
    history = list(
        db.scalars(
            select(MedicineLink).filter_by(record=body.record).order_by(MedicineLink.revision)
        )
    )
    if history and (history[0].owner != owner or history[0].subject != subject):
        raise denied
    receipts = {
        r.request: r
        for r in db.scalars(
            select(Outbound).filter_by(owner=owner).order_by(Outbound.batch, Outbound.before.desc())
        )
    }
    # 同一家庭行锁下，每笔出库最多有一个当前关联。
    active = {}
    for event in db.scalars(
        select(MedicineLink)
        .filter_by(owner=owner)
        .order_by(MedicineLink.record, MedicineLink.revision)
    ):
        active[event.record] = None if event.action == "detach" else event.request
    if isinstance(body, LinkChange):
        last = history[-1] if history else None
        repeat = (
            last
            and last.revision == body.revision + 1
            and (last.action, last.request) == (body.action, body.request)
        )
        if not repeat and body.revision != len(history):
            raise denied
        item = next((i for i in items if i.request == body.batch), None)
        if not item or item.unit != body.unit:
            raise denied
        old = receipts.get(body.request)
        if old and (old.batch, old.amount, old.before) != (body.batch, body.amount, body.before):
            raise denied
        if not repeat:
            if body.action == "detach":
                if active.get(body.record) != body.request:
                    raise denied
            elif active.get(body.record) or body.request in active.values():
                raise denied
            elif body.action == "new":
                if (
                    old
                    or history
                    or item.thousandths != body.before
                    or body.amount > body.before
                    or (item.unit not in ("克", "毫升") and body.amount % 1000)
                ):
                    raise denied
                row = Outbound(
                    owner=owner,
                    request=body.request,
                    batch=body.batch,
                    amount=body.amount,
                    before=body.before,
                )
                db.add(row)
                db.flush()
                receipts[row.request] = row
                item.thousandths -= row.amount
            elif not old:
                raise denied
            event = MedicineLink(
                record=body.record,
                revision=len(history) + 1,
                owner=owner,
                subject=subject,
                request=body.request,
                action=body.action,
            )
            db.add(event)
            history.append(event)
            active[body.record] = None if body.action == "detach" else body.request
    taken = set(active.values())
    own = {e.request for e in history}
    board = LinkBoard(
        items=items,
        receipts=[
            StockReceipt.model_validate(r, from_attributes=True)
            for k, r in receipts.items()
            if k not in taken or k in own
        ],
        events=[LinkEvent(action=e.action, request=e.request) for e in history],
    )
    db.commit()
    return board


class MedicineView(Base):
    __tablename__ = "medicine_views"
    __table_args__ = (
        ForeignKeyConstraint(
            ["owner", "batch"], ["medicine_intakes.owner", "medicine_intakes.request"]
        ),
        ForeignKeyConstraint(
            ["owner", "source"],
            ["cabinet_access.owner", "cabinet_access.scope"],
            ondelete="CASCADE",
        ),
        UniqueConstraint("owner", "batch", "device"),
        CheckConstraint("owner <> reader"),
    )
    ref: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    owner: Mapped[UUID]
    source: Mapped[UUID] = mapped_column(ForeignKey("device_sessions.scope_id", ondelete="CASCADE"))
    batch: Mapped[UUID]
    reader: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref", ondelete="CASCADE"))
    device: Mapped[UUID] = mapped_column(ForeignKey("device_sessions.scope_id", ondelete="CASCADE"))


class AllowMedicine(CabinetKey):
    source_code: str = Field(pattern="^[0-9a-f]{12}$")
    version: int
    batch: UUID
    recipient: str
    code: str = Field(pattern="^[0-9a-f]{12}$")


class WithdrawMedicine(CabinetKey):
    version: int
    ref: UUID


class SentMedicine(Model):
    ref: UUID
    batch: UUID
    recipient: str
    code: str


class ReceivedMedicine(Model):
    sender: str
    item: MedicineBatch


def device_code(member, scope):
    return sha256(member.bytes + scope.bytes).hexdigest()[:12]


def devices(family, member=None):
    query = (
        select(Membership, Account.public_id, DeviceSession.scope_id)
        .join(Person, Person.person_id == Membership.person_id)
        .join(Account, Account.account_id == Person.account_id)
        .join(DeviceSession, DeviceSession.account_id == Account.account_id)
        .where(
            Membership.family_id == family,
            Account.active,
            DeviceSession.trusted,
            DeviceSession.expires_at > func.clock_timestamp(),
        )
    )
    if member is not None:
        query = query.where(Membership.member_ref == member)
    return query


def change_view(db, body, owner, scope, denied):
    if isinstance(body, WithdrawMedicine):
        row = db.get(MedicineView, body.ref)
        if not row or row.owner != owner:
            raise denied
        db.delete(row)
    else:
        # 版本属于发起会话。另一台可信设备即使版本相同也不能重放旧确认。
        if body.source_code != device_code(owner, scope):
            raise denied
        candidates = [
            (m.member_ref, device)
            for m, _, device in db.execute(
                devices(body.family)
                .where(Account.public_id == body.recipient)
                .with_for_update(read=True, of=DeviceSession)
            )
            if m.member_ref != owner
            and device_code(m.member_ref, device) == body.code
            and adult(db, m)
        ]
        if len(candidates) != 1 or not db.get(Intake, (owner, body.batch)):
            raise denied
        reader, device = candidates[0]
        if db.scalar(select(MedicineView).filter_by(owner=owner, batch=body.batch, device=device)):
            raise denied
        db.add(
            MedicineView(owner=owner, source=scope, batch=body.batch, reader=reader, device=device)
        )
    db.flush()


def shared_inventory(db, body, owner, scope, enabled):
    sent, received = [], []
    if enabled:
        for view, recipient in db.execute(
            select(MedicineView, Account.public_id)
            .join(Membership, Membership.member_ref == MedicineView.reader)
            .join(Person, Person.person_id == Membership.person_id)
            .join(Account, Account.account_id == Person.account_id)
            .where(MedicineView.owner == owner)
        ):
            sent.append(
                SentMedicine(
                    ref=view.ref,
                    batch=view.batch,
                    recipient=recipient,
                    code=device_code(view.reader, view.device),
                )
            )
    # 先按接收成员和当前设备过滤，再复核授权来源，最后才取对应批次与汇总余量。
    for view in db.scalars(select(MedicineView).filter_by(reader=owner, device=scope)):
        permission = db.get(CabinetAccess, (view.owner, view.source))
        if not permission or not permission.enabled or permission.roster != body.roster:
            continue
        source = db.execute(
            devices(body.family, view.owner)
            .where(DeviceSession.scope_id == view.source)
            .with_for_update(read=True, of=DeviceSession)
        ).one_or_none()
        if not source or not adult(db, source[0]):
            continue
        batch = db.get(Intake, (view.owner, view.batch))
        item = MedicineBatch.model_validate_json(batch.payload)
        total = db.scalar(
            select(func.sum(Outbound.amount)).where(
                Outbound.owner == view.owner, Outbound.batch == view.batch
            )
        )
        # 只投影包装字段，避免以后扩展入库内容时把明细直接转发给接收方。
        visible = MedicineBatch(
            request=view.ref,
            name=item.name,
            specification=item.specification,
            lot=item.lot,
            location=item.location,
            unit=item.unit,
            thousandths=item.thousandths - int(total or 0),
            expiry=item.expiry,
        )
        received.append(ReceivedMedicine(sender=source[1], item=visible))
    return sent, received


class CabinetBoard(Model):
    code: str
    sent: list[SentMedicine]
    received: list[ReceivedMedicine]
    version: int
    enabled: bool
    items: list[MedicineBatch]


def cabinet(body, current, db, *, include_views=False, request=None):
    session, account, person = current
    denied = HTTPException(409, "cabinet_unavailable")
    if not session.trusted or body.actor != account.public_id:
        raise denied
    family = db.get(Family, body.family, with_for_update=True)
    member = db.get(Membership, (body.family, person.person_id), with_for_update=True)
    if not member or not adult(db, member) or family.roster_version != body.roster:
        raise denied
    owner = member.member_ref
    if not db.scalar(devices(body.family, owner).where(DeviceSession.scope_id == session.scope_id)):
        raise denied
    grant = db.get(CabinetAccess, (owner, session.scope_id))
    version = grant.version if grant else 0
    enabled = bool(grant and grant.enabled and grant.roster == body.roster)
    if isinstance(body, CabinetChange):
        if body.version != version:
            raise denied
        version += 1
        db.execute(delete(MedicineView).filter_by(owner=owner, source=session.scope_id))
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
    if isinstance(body, (AllowMedicine, WithdrawMedicine)):
        if not enabled or body.version != version:
            raise denied
        change_view(db, body, owner, session.scope_id, denied)
        version += 1
        grant.version = version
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
    if isinstance(body, LinkScope):
        if not enabled or body.version != version:
            raise denied
        if body.target != "self":
            from yangyang.care.api import record_scope

            if not body.target.startswith(f"{body.family}/"):
                raise denied
            record_scope(body, request, current, db, True)
        return link_board(db, body, owner, items, denied)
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
    db.flush()
    sent, received = [], []
    if include_views:
        sent, received = shared_inventory(db, body, owner, session.scope_id, enabled)
    code = device_code(owner, session.scope_id)
    db.commit()
    return CabinetBoard(
        code=code, sent=sent, received=received, version=version, enabled=enabled, items=items
    )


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


@router.post("/medicine/views", operation_id="medicineViews")
def medicine_views(body: CabinetKey, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db, include_views=True)


@router.post("/medicine/allow", operation_id="allowMedicine")
def allow_medicine(body: AllowMedicine, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db, include_views=True)


@router.post("/medicine/withdraw", operation_id="withdrawMedicine")
def withdraw_medicine(body: WithdrawMedicine, current: Current, db: DB) -> CabinetBoard:
    return cabinet(body, current, db, include_views=True)


@router.post("/medicine/links", operation_id="medicineLinks")
def medicine_links(body: LinkScope, request: Request, current: Current, db: DB) -> LinkBoard:
    return cabinet(body, current, db, request=request)


@router.post("/medicine/link", operation_id="medicineLink")
def medicine_link(body: LinkChange, request: Request, current: Current, db: DB) -> LinkBoard:
    return cabinet(body, current, db, request=request)
