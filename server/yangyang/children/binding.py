import hashlib
import secrets
from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request
from pydantic import Field
from sqlalchemy import JSON, DateTime, ForeignKey, delete, func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current, authenticate_phone, digest, profile
from yangyang.identity.models import Account, Challenge, DeviceSession, Person
from yangyang.identity.schema import Model, Problem, SignIn, VerifyRequest

from .joins import now
from .models import ChildManager, ChildOrigin
from .parents import guardian_versions, valid_manager

router = APIRouter(
    prefix="/v1/bindings", responses={n: {"model": Problem} for n in (401, 409, 422)}
)


class Binding(Base):
    __tablename__ = "child_bindings"
    ref: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    kid: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"))
    actor: Mapped[UUID]
    snapshot: Mapped[dict] = mapped_column(JSON)
    votes: Mapped[list] = mapped_column(JSON, default=list)
    expires: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    key: Mapped[bytes | None] = mapped_column(unique=True)
    target: Mapped[str | None]
    phone: Mapped[bytes | None]
    password: Mapped[bytes | None]
    existing: Mapped[bool] = mapped_column(default=False)
    state: Mapped[str] = mapped_column(default="open")


class StartBinding(Model):
    authorization: UUID


class IssuedCode(Model):
    ref: UUID
    code: str


class BindingItem(Model):
    ref: UUID
    name: str
    target: str


class BindingQueue(Model):
    items: list[BindingItem]


class AcceptBinding(Model):
    ref: UUID
    code: str = Field(min_length=16, max_length=64)
    password: str = Field(max_length=128)
    challenge: str = Field(max_length=36)
    sms: str = Field(max_length=6)
    existing: bool
    consent: bool


class BindingVote(Model):
    ref: UUID
    target: str
    approve: bool


class BindingStatus(Model):
    status: str


class ChildLogin(Model):
    public_id: str = Field(pattern=r"^YY[0-9]{10}$")
    password: str = Field(min_length=10, max_length=128)
    device: Literal["ios", "android"]


def stop():
    raise HTTPException(409, "binding_unavailable")


def context(db, kid, actor):
    p = db.get(Person, kid, with_for_update=True)
    o = db.get(ChildOrigin, kid, with_for_update=True)
    m = db.get(ChildManager, (kid, actor), with_for_update=True)
    guardians = guardian_versions(db, kid)
    # 只固定发起人和孩子共有的家庭，避免暴露另一家的信息。
    shared = (
        select(Membership.family_id).join(Person).where(Person.account_id == actor).correlate(None)
    )
    homes = {
        str(f.family_id): [f.name, f.roster_version, str(r.member_ref)]
        for r, f in db.execute(
            select(Membership, Family)
            .join(Family)
            .where(Membership.person_id == kid, Membership.family_id.in_(shared))
            .order_by(Family.family_id)
            .with_for_update()
        )
    }
    age = (
        db.scalar(select(func.date_part("year", func.age(o.birth_date))))
        if o and o.birth_date
        else None
    )
    if (
        not homes
        or p.account_id
        or not valid_manager(m, now(db))
        or actor not in guardians
        or age is None
        or not 7 <= age < 18
    ):
        stop()
    return p, {
        "guardians": {str(k): str(v) for k, v in guardians.items()},
        "homes": homes,
        "birth": str(o.birth_date),
        "authorization": str(m.authorization_ref),
        "name": p.nickname,
    }


def check(db, b):
    if not b or b.state != "open":
        stop()
    p, s = context(db, b.kid, b.actor)
    if s != b.snapshot or b.expires <= now(db):
        stop()
    return p


def item(b):
    return BindingItem(
        ref=b.ref,
        name=b.snapshot["name"]
        + " · "
        + b.snapshot["birth"][:4]
        + " 年出生"
        + " · "
        + "、".join(h[0] for h in b.snapshot["homes"].values()),
        target=b.target or "",
    )


@router.post("", operation_id="startBinding")
def start(body: StartBinding, current: Current, db: DB, request: Request) -> IssuedCode:
    actor = current[1].account_id
    kid = db.scalar(
        select(ChildManager.child_id).where(
            ChildManager.authorization_ref == body.authorization, ChildManager.account_id == actor
        )
    )
    if not kid:
        stop()
    _, s = context(db, kid, actor)
    if str(body.authorization) != s["authorization"]:
        stop()
    code = secrets.token_urlsafe(16)
    b = Binding(
        kid=kid,
        actor=actor,
        snapshot=s,
        key=digest(request, "bind", code),
        expires=now(db) + timedelta(minutes=15),
    )
    db.add(b)
    db.flush()
    result = IssuedCode(ref=b.ref, code=code)
    db.commit()
    return result


def derive(password, ref):
    return hashlib.scrypt(password.encode(), salt=ref.bytes, n=16384, r=8, p=1)


@router.post("/accept", operation_id="acceptBinding")
def accept(body: AcceptBinding, db: DB, request: Request) -> BindingItem:
    b = db.scalar(
        select(Binding).where(Binding.key == digest(request, "bind", body.code)).with_for_update()
    )
    check(db, b)
    if b.ref != body.ref or not body.consent:
        stop()
    b.target = f"YY{secrets.randbelow(10**10):010d}"
    if body.challenge:
        try:
            proof = VerifyRequest(
                challenge_id=UUID(body.challenge), code=body.sms, nickname="", device="ios"
            )
        except ValueError:
            stop()
        challenge, _ = authenticate_phone(proof, request, db)
        b.phone = challenge.phone_key
        a = db.scalar(select(Account).where(Account.phone_key == b.phone).with_for_update())
        if bool(a) != body.existing:
            stop()
        if a:
            if not a.active or db.scalar(select(Person).where(Person.account_id == a.account_id)):
                raise HTTPException(409, "profile_conflict")
            b.target = a.public_id
            b.existing = True
    else:
        if body.sms or body.existing or len(body.password.strip()) < 10:
            stop()
        b.password = derive(body.password, b.ref)
    if b.expires <= now(db):
        stop()
    b.key = None
    result = item(b)
    db.commit()
    return result


@router.get("", operation_id="bindingQueue")
def queue(current: Current, db: DB) -> BindingQueue:
    actor = current[1].account_id
    items = []
    for b in db.scalars(
        select(Binding).where(
            Binding.state == "open", Binding.expires > now(db), Binding.target.is_not(None)
        )
    ):
        if str(actor) in b.snapshot["guardians"] and str(actor) not in b.votes:
            try:
                check(db, b)
            except HTTPException:
                continue
            items.append(item(b))
    return BindingQueue(items=items)


@router.post("/review", operation_id="reviewBinding")
def review(body: BindingVote, current: Current, db: DB) -> BindingStatus:
    b = db.get(Binding, body.ref, with_for_update=True)
    p = check(db, b)
    actor = str(current[1].account_id)
    if actor not in b.snapshot["guardians"] or actor in b.votes or b.target != body.target:
        stop()
    b.votes = [*b.votes, actor]
    if not body.approve:
        b.state = "denied"
        b.password = b.phone = None
    elif set(b.votes) == set(b.snapshot["guardians"]):
        if b.phone:
            sms = db.get(Challenge, b.phone, with_for_update=True)
            if not sms or sms.reassigned:
                stop()
        a = db.scalar(select(Account).where(Account.public_id == b.target).with_for_update())
        if b.existing:
            if (
                not a
                or not a.active
                or a.phone_key != b.phone
                or db.scalar(select(Person).where(Person.account_id == a.account_id))
            ):
                stop()
        else:
            if a or (b.phone and db.scalar(select(Account).where(Account.phone_key == b.phone))):
                stop()
            a = Account(public_id=b.target, phone_key=b.phone)
            db.add(a)
            try:
                db.flush()
            except IntegrityError:
                db.rollback()
                stop()
        if b.existing:
            db.execute(delete(DeviceSession).where(DeviceSession.account_id == a.account_id))
        if b.expires <= now(db):
            stop()
        p.account_id = a.account_id
        b.state = "bound"
        b.phone = None
    result = BindingStatus(status="waiting" if b.state == "open" else b.state)
    db.commit()
    return result


@router.post("/login", operation_id="childLogin")
def login(body: ChildLogin, db: DB, request: Request) -> SignIn:
    row = db.execute(
        select(Binding, Account, Person)
        .join(Person, Person.person_id == Binding.kid)
        .join(Account, Account.account_id == Person.account_id)
        .where(
            Binding.state == "bound",
            Binding.target == body.public_id,
            Account.public_id == body.public_id,
            Account.active,
        )
    ).first()
    if (
        not row
        or not row[0].password
        or not secrets.compare_digest(row[0].password, derive(body.password, row[0].ref))
    ):
        raise HTTPException(401, "invalid_login")
    _, a, p = row
    token = secrets.token_urlsafe(32)
    db.add(
        DeviceSession(
            token_key=digest(request, "token", token),
            device=body.device,
            account_id=a.account_id,
            expires_at=now(db) + timedelta(days=30),
        )
    )
    result = SignIn(token=token, profile=profile(a, p), created=False)
    db.commit()
    return result


class CodeCheck(Model):
    nickname: str = Field(min_length=1, max_length=128)
    code: str = Field(min_length=16, max_length=64)


@router.post("/preview", operation_id="previewBinding")
def preview(body: CodeCheck, db: DB, request: Request) -> BindingItem:
    b = db.scalar(
        select(Binding).where(Binding.key == digest(request, "bind", body.code)).with_for_update()
    )
    check(db, b)
    if body.nickname != b.snapshot["name"]:
        stop()
    return item(b)


class AddChildPhone(Model):
    challenge_id: UUID
    code: str = Field(pattern=r"^[0-9]{6}$")
    password: str = Field(min_length=10, max_length=128)


@router.post("/phone", operation_id="addChildPhone")
def add_child_phone(
    body: AddChildPhone, current: Current, db: DB, request: Request
) -> BindingStatus:
    _, account, person = current
    binding = db.scalar(
        select(Binding).where(
            Binding.kid == person.person_id,
            Binding.target == account.public_id,
            Binding.state == "bound",
        )
    )
    if account.phone_key or not binding or not binding.password:
        raise HTTPException(409, "phone_unavailable")
    if not secrets.compare_digest(binding.password, derive(body.password, binding.ref)):
        raise HTTPException(401, "invalid_login")
    challenge, _ = authenticate_phone(body, request, db)
    # 等待并发请求完成后重新读取，禁止后提交的号码替换先绑定的号码。
    locked = db.scalar(
        select(Account)
        .where(
            Account.account_id == account.account_id, Account.active, Account.phone_key.is_(None)
        )
        .with_for_update()
    )
    if not locked:
        raise HTTPException(409, "phone_unavailable")
    if db.scalar(select(Account.account_id).where(Account.phone_key == challenge.phone_key)):
        db.commit()
        raise HTTPException(409, "phone_review")
    locked.phone_key = challenge.phone_key
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(409, "phone_review") from None
    return BindingStatus(status="bound")
