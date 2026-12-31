import hashlib
import hmac
import secrets
from datetime import timedelta
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import Field
from sqlalchemy import String, delete, func, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .capacity import CapacityRequest, CapacityState, capacity
from .discussion import ExperienceRequest, ExperienceView, discuss
from .groups import CircleBoard, InterestCommand, groups
from .models import Account, Challenge, CloudSample, Community, DeviceSession, Person
from .moderation import ModerationRequest, ModerationView, moderate
from .overflow import MigrationRequest, MigrationView, migration
from .passwords import hash_password, verify_password
from .pool import PoolChange, PoolView, pool
from .quota import personal_grants
from .schema import (
    FamilyAvatar,
    Model,
    Nickname,
    PasswordChange,
    PasswordLogin,
    PasswordProof,
    PhonePassword,
    Problem,
    Profile,
    Registration,
    SignIn,
)

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 409, 422, 429)})


def database(request: Request):
    with request.app.state.sessions() as session:
        yield session


DB = Annotated[Session, Depends(database)]


def digest(request: Request, purpose: str, value: str) -> bytes:
    return hmac.digest(request.app.state.key, f"{purpose}:{value}".encode(), "sha256")


def check_available(db, phone_key):
    # Historical reassignment flags still block reuse. Never issue or consume SMS codes.
    marker = db.get(Challenge, phone_key)
    if marker and marker.reassigned:
        raise HTTPException(409, "phone_unavailable")


@router.post("/registrations", operation_id="register")
def register(body: Registration, request: Request, db: DB) -> SignIn:
    if not body.nickname:
        raise HTTPException(422, "nickname_required")
    key = digest(request, "phone", body.phone)
    check_available(db, key)
    password_hash = hash_password(body.password)
    for _ in range(5):
        account = db.scalar(
            insert(Account)
            .values(
                phone_key=key,
                password_hash=password_hash,
                public_id=f"YY{secrets.randbelow(10**10):010d}",
            )
            .on_conflict_do_nothing()
            .returning(Account)
        )
        if account:
            person = Person(account_id=account.account_id, nickname=body.nickname)
            db.add(person)
            return issue_session(request, db, account, person, body.device, True)
        if db.scalar(select(Account.account_id).where(Account.phone_key == key)):
            raise HTTPException(409, "phone_unavailable")
    raise HTTPException(503, "try_again")


@router.post("/sessions", operation_id="login")
def login(body: PasswordLogin, request: Request, db: DB) -> SignIn:
    key = digest(request, "phone", body.phone)
    account = db.scalar(select(Account).where(Account.phone_key == key).with_for_update())
    verify_password(db, account, body.password)
    check_available(db, key)
    person = db.scalar(select(Person).where(Person.account_id == account.account_id))
    if not person:
        raise HTTPException(409, "binding_required")
    return issue_session(request, db, account, person, body.device, False)


def profile(account: Account, person: Person, *, own: bool = False) -> Profile:
    return Profile(
        yangyang_id=account.public_id,
        nickname=person.nickname,
        avatar=(person.family_avatar or "") if own else "",
        avatar_photo=(person.family_avatar_photo or "") if own else "",
    )


def issue_session(request, db, account, person, device, created):
    now = db.scalar(select(func.clock_timestamp()))
    trusted = created
    token = secrets.token_urlsafe(32)
    db.add(
        DeviceSession(
            token_key=digest(request, "password-session", token),
            device=device,
            trusted=trusted,
            pair_code=None if trusted else secrets.token_hex(6),
            account_id=account.account_id,
            expires_at=now + timedelta(days=30),
        )
    )
    result = SignIn(token=token, profile=profile(account, person, own=True), created=created)
    db.commit()
    return result


def current_session(
    request: Request,
    db: DB,
    credentials: Annotated[
        HTTPAuthorizationCredentials | None, Depends(HTTPBearer(auto_error=False))
    ],
):
    if credentials:
        row = db.execute(
            select(DeviceSession, Account, Person)
            .join(Account, Account.account_id == DeviceSession.account_id)
            .join(Person, Person.account_id == Account.account_id)
            .where(
                DeviceSession.token_key
                == digest(request, "password-session", credentials.credentials),
                DeviceSession.expires_at > func.now(),
                Account.active,
                Account.phone_key.is_not(None),
                Account.password_hash.is_not(None),
            )
        ).one_or_none()
        if row:
            # Hold a shared transaction lock until this request finishes.
            db.scalar(select(func.pg_advisory_xact_lock_shared(session_lock(row[0]))))
            if db.scalar(
                select(DeviceSession.scope_id).where(
                    DeviceSession.scope_id == row[0].scope_id,
                    DeviceSession.expires_at > func.clock_timestamp(),
                )
            ):
                return row
    raise HTTPException(401, "sign_in_required")


Current = Annotated[tuple[DeviceSession, Account, Person], Depends(current_session)]


class FreeQuota(Model):
    owner: str
    free_gb: int


@router.get("/me/quota", operation_id="freeQuota")
def free_quota(current: Current, db: DB) -> FreeQuota:
    _, account, person = current
    grants = personal_grants(db, {person.person_id})
    if account.account_id not in grants:
        raise HTTPException(401, "sign_in_required")
    return FreeQuota(owner=account.public_id, free_gb=grants[account.account_id])


@router.get("/me", operation_id="myProfile")
def me(current: Current) -> Profile:
    return profile(current[1], current[2], own=True)


@router.delete("/session", operation_id="signOut", status_code=204)
def logout(db: DB, current: Current):
    db.delete(current[0])
    db.commit()


def lock_account_session(db, current):
    session, account, _ = current
    db.refresh(account, with_for_update=True)
    valid = db.scalar(
        select(DeviceSession)
        .where(
            DeviceSession.token_key == session.token_key,
            DeviceSession.expires_at > func.clock_timestamp(),
        )
        .with_for_update()
    )
    if not account.active or not account.password_hash or not valid:
        raise HTTPException(401, "sign_in_required")
    return account


def lock_self(db, current):
    account = lock_account_session(db, current)
    person = current[2]
    db.refresh(person, with_for_update=True)
    if person.account_id != account.account_id:
        raise HTTPException(401, "sign_in_required")
    return account, person


@router.post("/me/nickname", operation_id="renameSelf")
def rename_self(body: Nickname, db: DB, current: Current) -> Profile:
    if not body.nickname:
        raise HTTPException(422, "nickname_required")
    account, person = lock_self(db, current)
    person.nickname = body.nickname
    result = profile(account, person, own=True)
    db.commit()
    return result


@router.put("/me/family-avatar", operation_id="setFamilyAvatar")
def set_family_avatar(body: FamilyAvatar, db: DB, current: Current) -> Profile:
    account, person = lock_self(db, current)
    person.family_avatar = body.avatar
    person.family_avatar_photo = body.photo or None
    result = profile(account, person, own=True)
    db.commit()
    return result


@router.put("/me/family-avatar/default", operation_id="initializeFamilyAvatar")
def initialize_family_avatar(body: FamilyAvatar, db: DB, current: Current) -> Profile:
    account, person = lock_self(db, current)
    if person.family_avatar is None:
        person.family_avatar = body.avatar
        person.family_avatar_photo = body.photo or None
    result = profile(account, person, own=True)
    db.commit()
    return result


def change_scope(current):
    return "change:" + current[0].token_key.hex() + ":" + (current[1].phone_key or b"").hex() + ":"


@router.post("/me/phone", operation_id="changePhone")
def change_phone(body: PhonePassword, request: Request, db: DB, current: Current) -> Profile:
    account, _ = lock_self(db, current)
    if not account.phone_key:
        raise HTTPException(409, "binding_required")
    verify_password(db, account, body.password)
    key = digest(request, "phone", body.phone)
    check_available(db, key)
    if key == account.phone_key:
        raise HTTPException(409, "phone_unavailable")
    account.phone_key = key
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        raise HTTPException(409, "phone_unavailable") from None
    return finish_credential_change(request, db, current)


def verify_current_password(db: Session, account: Account, password: str):
    try:
        verify_password(db, account, password)
    except HTTPException as error:
        if error.status_code == 401:
            raise HTTPException(409, "verification_failed") from error
        raise


def lock_for_revocation(db: Session, target: DeviceSession):
    # Never wait on a request which might itself need the account lock.
    if not db.scalar(select(func.pg_try_advisory_xact_lock(session_lock(target)))):
        raise HTTPException(409, "device_busy")


def finish_credential_change(request: Request, db: Session, current: Current) -> Profile:
    session, account, person = current
    others = (
        DeviceSession.account_id == account.account_id,
        DeviceSession.token_key != session.token_key,
    )
    for target in db.scalars(select(DeviceSession).where(*others)):
        lock_for_revocation(db, target)
    db.execute(delete(DeviceSession).where(*others))
    # An old password proof must not authorize a later account closure, even here.
    keys = [digest(request, purpose, account.public_id) for purpose in ("review", "closure")]
    db.execute(delete(Challenge).where(Challenge.phone_key.in_(keys)))
    result = profile(account, person, own=True)
    db.commit()
    return result


@router.post("/me/password", operation_id="changePassword")
def change_password(body: PasswordChange, request: Request, db: DB, current: Current) -> Profile:
    account, _ = lock_self(db, current)
    if not account.phone_key:
        raise HTTPException(409, "binding_required")
    verify_current_password(db, account, body.password)
    check_available(db, account.phone_key)
    if body.password == body.new_password:
        raise HTTPException(409, "password_unchanged")
    account.password_hash = hash_password(body.new_password)
    return finish_credential_change(request, db, current)


class DeviceInfo(Model):
    session_id: str
    device: str
    code: str
    trusted: bool


class DeviceBoard(Model):
    here: DeviceInfo
    others: list[DeviceInfo]
    pending: list[DeviceInfo]
    can_recover: bool


class DeviceApproval(PasswordProof):
    recover: bool
    code: str


def has_trusted(db, session):
    return (
        db.scalar(
            select(DeviceSession).where(
                DeviceSession.account_id == session.account_id,
                DeviceSession.trusted,
                DeviceSession.expires_at > func.clock_timestamp(),
            )
        )
        is not None
    )


def device_info(row):
    return DeviceInfo(
        session_id=str(row.scope_id),
        device=row.device,
        code=row.pair_code or "",
        trusted=row.trusted,
    )


def pending_devices(session):
    return select(DeviceSession).where(
        DeviceSession.account_id == session.account_id,
        DeviceSession.token_key != session.token_key,
        DeviceSession.expires_at > func.clock_timestamp(),
        DeviceSession.pair_code.is_not(None),
        ~DeviceSession.trusted,
    )


@router.get("/devices", operation_id="deviceBoard")
def device_board(current: Current, db: DB) -> DeviceBoard:
    session = current[0]
    rows = (
        db.scalars(
            select(DeviceSession).where(
                DeviceSession.account_id == session.account_id,
                DeviceSession.token_key != session.token_key,
                DeviceSession.expires_at > func.clock_timestamp(),
            )
        ).all()
        if session.trusted
        else []
    )
    return DeviceBoard(
        can_recover=not has_trusted(db, session),
        here=device_info(session),
        others=[device_info(r) for r in rows],
        pending=[device_info(r) for r in rows if not r.trusted and r.pair_code],
    )


@router.post("/devices", operation_id="approveDevice")
def approve_device(body: DeviceApproval, current: Current, db: DB) -> DeviceInfo:
    account, _ = lock_self(db, current)
    session = current[0]
    if body.recover:
        if session.trusted or session.pair_code != body.code or has_trusted(db, session):
            raise HTTPException(409, "device_unavailable")
        target = session
    else:
        if not session.trusted:
            raise HTTPException(409, "trusted_device_required")
        target = db.scalar(
            pending_devices(session).where(DeviceSession.pair_code == body.code).with_for_update()
        )
        if not target:
            raise HTTPException(409, "device_unavailable")
    verify_current_password(db, account, body.password)
    target.trusted = True
    target.pair_code = None
    result = device_info(target)
    db.commit()
    return result


def session_lock(session):
    return int.from_bytes(session.scope_id.bytes[:8], "big", signed=True)


class DeviceRevocation(PasswordProof):
    session_id: str


@router.post("/devices/revoke", operation_id="revokeDevice")
def revoke_device(body: DeviceRevocation, current: Current, db: DB) -> DeviceInfo:
    account, _ = lock_self(db, current)
    session = current[0]
    if not session.trusted:
        raise HTTPException(409, "trusted_device_required")
    target = db.scalar(
        select(DeviceSession).where(
            DeviceSession.account_id == session.account_id,
            DeviceSession.token_key != session.token_key,
            DeviceSession.expires_at > func.clock_timestamp(),
            DeviceSession.scope_id.cast(String) == body.session_id,
        )
    )
    if not target:
        raise HTTPException(409, "device_unavailable")
    verify_current_password(db, account, body.password)
    lock_for_revocation(db, target)
    result = device_info(target)
    db.delete(target)
    db.commit()
    return result


class QuotaSample(Model):
    sample: int = Field(gt=0, le=2147483647)


class QuotaUpload(QuotaSample):
    content: str = Field(min_length=1, max_length=6000, pattern=r"^[^\x00]+$")


class StoredSample(QuotaSample):
    checksum: str


class Usage(Model):
    created: bool
    files: list[StoredSample]
    owner: str
    used_bytes: int
    limit_bytes: int
    check_space: bool
    migrate_files: bool
    accepted: bool


def cloud_owner(current):
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    return current[1]


def sample_usage(db: Session, current, body: QuotaUpload | None = None) -> Usage:
    account = cloud_owner(current)
    # Local simulation only: each GB of entitlement supplies 1000 test bytes.
    _, limit = pool(db, account)
    return account_usage(db, account, limit, body)


def account_usage(db: Session, account: Account, limit: int, body: QuotaUpload | None) -> Usage:
    owner = account.account_id
    if body:
        db.execute(select(Account.account_id).where(Account.account_id == owner).with_for_update())
    # One snapshot for the bounded simulation, including on read-only requests.
    files = {
        row.sample: row for row in db.scalars(select(CloudSample).where(CloudSample.owner == owner))
    }
    before = used = sum(row.size_bytes for row in files.values() if not row.held)
    accepted = True
    if body:
        existing = files.get(body.sample)
        size = len(body.content.encode())
        if existing:
            if existing.held or existing.content != body.content:
                raise HTTPException(409, "file_id_conflict")
        elif used + size > limit:
            accepted = False
        else:
            files[body.sample] = CloudSample(
                owner=owner, sample=body.sample, size_bytes=size, content=body.content
            )
            db.add(files[body.sample])
            used += size
    result = Usage(
        files=[
            StoredSample(
                sample=row.sample, checksum=hashlib.sha256(row.content.encode()).hexdigest()
            )
            for row in files.values()
            if not row.held
        ],
        owner=account.public_id,
        used_bytes=used,
        limit_bytes=limit,
        created=used > before,
        accepted=accepted,
        check_space=before * 100 < limit * 80 <= used * 100,
        migrate_files=before * 100 < limit * 95 <= used * 100,
    )
    if body:
        db.commit()
    return result


@router.get("/me/quota/usage", operation_id="quotaUsage")
def quota_usage(current: Current, db: DB) -> Usage:
    return sample_usage(db, current)


@router.post("/me/quota/samples", operation_id="uploadSample")
def upload_sample(body: QuotaUpload, current: Current, db: DB) -> Usage:
    return sample_usage(db, current, body)


class SampleExport(Model):
    content: str


@router.post("/me/quota/export", operation_id="exportSample")
def export_sample(body: QuotaSample, current: Current, db: DB) -> SampleExport:
    row = db.get(CloudSample, (cloud_owner(current).account_id, body.sample))
    if row is None:
        raise HTTPException(404, "sample_missing")
    return SampleExport(content=row.content)


@router.get("/me/quota/capacity", operation_id="capacityStatus")
def capacity_status(current: Current, db: DB) -> CapacityState:
    return capacity(db, cloud_owner(current))


@router.post("/me/quota/capacity", operation_id="confirmCapacity")
def confirm_capacity(body: CapacityRequest, current: Current, db: DB) -> CapacityState:
    account = cloud_owner(current)
    view, _ = pool(db, account)
    if any(not s.manager and s.status == "active" for s in view.slots):
        raise HTTPException(409, "leave_pool_first")
    result = capacity(db, account, body)
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise HTTPException(409, "receipt_conflict") from exc
    return result


@router.get("/me/quota/pool", operation_id="familyPool")
def family_pool(current: Current, db: DB) -> PoolView:
    return pool(db, cloud_owner(current))[0]


@router.post("/me/quota/pool", operation_id="changePool")
def change_pool(body: PoolChange, current: Current, db: DB) -> PoolView:
    view, _ = pool(db, cloud_owner(current), body)
    db.commit()
    return view


@router.post("/me/quota/migration", operation_id="reviewMigration")
def review_migration(body: MigrationRequest, current: Current, db: DB) -> MigrationView:
    result = migration(db, cloud_owner(current), body)
    db.commit()
    return result


class CommunityDraft(Model):
    alias: str = Field(pattern="^(晚风|晨星|青岚|溪月)(小屋|漫游|听雨|看海)?$")
    portrait: Literal["松树", "花朵", "太阳"]
    intro: Literal["喜欢散步", "爱读好书", "记录四季"]


class CommunityPreview(Model):
    public_id: str
    alias: str
    portrait: str
    intro: str


@router.get("/me/community", operation_id="communityPreview")
def community_preview(db: DB, current: Current) -> CommunityPreview:
    row = db.get(Community, current[1].account_id)
    if row is None:
        return CommunityPreview(public_id="", alias="", portrait="", intro="")
    draft = CommunityDraft(alias=row.alias, portrait=row.portrait, intro=row.intro)
    return CommunityPreview(public_id=row.public_id, **draft.model_dump())


@router.post("/me/community", operation_id="saveCommunity")
def save_community(body: CommunityDraft, db: DB, current: Current) -> CommunityPreview:
    fields = body.model_dump()
    account = lock_account_session(db, current)
    key = db.scalar(
        insert(Community)
        .values(owner=account.account_id, public_id="cm_" + secrets.token_hex(16), **fields)
        .on_conflict_do_update(index_elements=[Community.owner], set_=fields)
        .returning(Community.public_id)
    )
    db.commit()
    return CommunityPreview(public_id=key, **fields)


@router.post("/me/moderation", operation_id="moderateExperience")
def moderate_experience(body: ModerationRequest, db: DB, current: Current) -> ModerationView:
    return moderate(db, lock_account_session(db, current), body)


@router.post("/me/discussion", operation_id="discussion")
def discussion(body: ExperienceRequest, db: DB, current: Current) -> ExperienceView:
    return discuss(db, lock_account_session(db, current), body)


@router.post("/me/groups", operation_id="interestGroups")
def interest_groups(body: InterestCommand, db: DB, current: Current) -> CircleBoard:
    return groups(db, lock_account_session(db, current), body)
