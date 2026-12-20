import hmac
import secrets
from datetime import timedelta
from typing import Annotated
from uuid import uuid4

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import delete, func, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Session

from .models import Account, Challenge, DeviceSession, Person
from .schema import (
    Nickname,
    PhoneChallenge,
    PhoneProof,
    PhoneRecovery,
    PhoneRequest,
    Problem,
    Profile,
    ReviewRecovery,
    SignIn,
    VerifyRequest,
)

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 422, 429)})
RETRY_SECONDS = 60
LIFETIME_SECONDS = 300
MAX_ATTEMPTS = 5


def database(request: Request):
    with request.app.state.sessions() as session:
        yield session


DB = Annotated[Session, Depends(database)]


def digest(request: Request, purpose: str, value: str) -> bytes:
    return hmac.digest(request.app.state.key, f"{purpose}:{value}".encode(), "sha256")


@router.post("/challenges", operation_id="sendCode")
def send_code(body: PhoneRequest, request: Request, db: DB) -> PhoneChallenge:
    return challenge_for(body, request, db, "")


def challenge_for(body, request, db, scope, purpose="phone"):
    phone_key = digest(request, purpose, body.phone)
    challenge_id = uuid4()
    code = f"{secrets.randbelow(1000000):06d}"
    now = db.scalar(select(func.clock_timestamp()))
    data = {
        "challenge_id": challenge_id,
        "code_key": digest(request, scope + str(challenge_id), code),
        "attempts": 0,
        "expires_at": now + timedelta(seconds=LIFETIME_SECONDS),
        "retry_at": now + timedelta(seconds=RETRY_SECONDS),
    }
    # 同一手机号只有一行。并发发送只允许一次更新，重发使旧凭证立即失效。
    statement = (
        insert(Challenge)
        .values(phone_key=phone_key, **data)
        .on_conflict_do_update(
            index_elements=[Challenge.phone_key], set_=data, where=Challenge.retry_at <= now
        )
        .returning(Challenge.challenge_id)
    )
    if db.scalar(statement) is None:
        raise HTTPException(429, "resend_later")
    db.commit()
    return PhoneChallenge(
        challenge_id=challenge_id,
        expires_in=LIFETIME_SECONDS,
        retry_after=RETRY_SECONDS,
        development_code=code,
    )


def find_or_create(db: Session, phone_key: bytes, nickname: str):
    account = db.scalar(select(Account).where(Account.phone_key == phone_key).with_for_update())
    if account is not None:
        if not account.active:
            raise HTTPException(401, "account_unavailable")
        person = db.scalars(
            select(Person).where(Person.account_id == account.account_id)
        ).one_or_none()
        if person is None:
            raise HTTPException(409, "binding_required")
        return account, person, False
    if not nickname:
        raise HTTPException(422, "nickname_required")

    # 外部 ID 独立于档案和登录凭据。唯一冲突只重试公开编号。
    for _ in range(5):
        account = db.scalar(
            insert(Account)
            .values(phone_key=phone_key, public_id=f"YY{secrets.randbelow(10**10):010d}")
            .on_conflict_do_nothing(index_elements=[Account.public_id])
            .returning(Account)
        )
        if account:
            person = Person(account_id=account.account_id, nickname=nickname)
            db.add(person)
            return account, person, True
    raise HTTPException(503, "try_again")


def profile(account: Account, person: Person) -> Profile:
    return Profile(yangyang_id=account.public_id, nickname=person.nickname)


@router.post("/sessions", operation_id="verifyCode")
def verify_code(body: VerifyRequest, request: Request, db: DB) -> SignIn:
    challenge, now = authenticate_phone(body, request, db)
    account, person, created = find_or_create(db, challenge.phone_key, body.nickname)
    return issue_session(request, db, account, person, body.device, now, created)


def issue_session(request, db, account, person, device, now, created):
    token = secrets.token_urlsafe(32)
    db.add(
        DeviceSession(
            token_key=digest(request, "token", token),
            device=device,
            account_id=account.account_id,
            expires_at=now + timedelta(days=30),
        )
    )
    result = SignIn(token=token, profile=profile(account, person), created=created)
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
                DeviceSession.token_key == digest(request, "token", credentials.credentials),
                DeviceSession.expires_at > func.now(),
                Account.active,
            )
        ).one_or_none()
        if row:
            return row
    raise HTTPException(401, "sign_in_required")


Current = Annotated[tuple[DeviceSession, Account, Person], Depends(current_session)]


@router.get("/me", operation_id="myProfile")
def me(current: Current) -> Profile:
    return profile(current[1], current[2])


@router.delete("/session", operation_id="signOut", status_code=204)
def logout(db: DB, current: Current):
    db.delete(current[0])
    db.commit()


def authenticate_phone(body, request, db, scope=""):
    challenge = db.scalar(
        select(Challenge).where(Challenge.challenge_id == body.challenge_id).with_for_update()
    )
    now = db.scalar(select(func.clock_timestamp()))
    if challenge and challenge.reassigned:
        raise HTTPException(401, "phone_reassigned")
    if not challenge or challenge.expires_at <= now or challenge.attempts >= MAX_ATTEMPTS:
        raise HTTPException(401, "code_expired")
    if not hmac.compare_digest(
        challenge.code_key, digest(request, scope + str(body.challenge_id), body.code)
    ):
        challenge.attempts += 1
        exhausted = challenge.attempts >= MAX_ATTEMPTS
        db.commit()
        raise HTTPException(401, "code_expired" if exhausted else "wrong_code")

    challenge.expires_at = now
    return challenge, now


@router.post("/recover/phone", operation_id="recoverPhone")
def recover_phone(body: PhoneRecovery, request: Request, db: DB) -> SignIn:
    if not body.confirmed:
        raise HTTPException(401, "recovery_failed")
    challenge, _ = authenticate_phone(body, request, db)
    return recover(body, request, db, challenge.phone_key)


@router.post("/recover/review", operation_id="recoverReview")
def recover_review(body: ReviewRecovery, request: Request, db: DB) -> SignIn:
    if not body.confirmed:
        raise HTTPException(401, "recovery_failed")
    return recover(body, request, db, None)


def recover(body, request, db, phone_key):
    failed = HTTPException(401, "recovery_failed")
    account = db.scalar(
        select(Account).where(Account.public_id == body.public_id, Account.active).with_for_update()
    )
    if not account:
        raise failed
    review = db.get(Challenge, digest(request, "review", body.public_id), with_for_update=True)
    now = db.scalar(select(func.clock_timestamp()))
    if phone_key is not None:
        if account.phone_key != phone_key:
            raise failed
    elif (
        not review
        or review.expires_at <= now
        or not hmac.compare_digest(
            review.code_key, digest(request, "receipt", f"{body.device}:{body.receipt}")
        )
    ):
        raise failed
    person = db.scalar(select(Person).where(Person.account_id == account.account_id))
    if not person:
        raise failed
    if review:
        db.delete(review)
    db.execute(delete(DeviceSession).where(DeviceSession.account_id == account.account_id))
    return issue_session(request, db, account, person, body.device, now, False)


def lock_self(db, current):
    session, account, person = current
    db.refresh(account, with_for_update=True)
    valid = db.scalar(
        select(DeviceSession)
        .where(
            DeviceSession.token_key == session.token_key,
            DeviceSession.expires_at > func.clock_timestamp(),
        )
        .with_for_update()
    )
    if not account.active or not valid:
        raise HTTPException(401, "sign_in_required")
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
    result = profile(account, person)
    db.commit()
    return result


def change_scope(current):
    return "change:" + current[0].token_key.hex() + ":" + (current[1].phone_key or b"").hex() + ":"


@router.post("/me/challenge", operation_id="changeCode")
def change_code(body: PhoneRequest, request: Request, db: DB, current: Current) -> PhoneChallenge:
    if not current[1].phone_key:
        raise HTTPException(409, "binding_required")
    return challenge_for(body, request, db, change_scope(current))


@router.post("/me/phone", operation_id="changePhone")
def change_phone(body: PhoneProof, request: Request, db: DB, current: Current) -> Profile:
    scope = change_scope(current)
    challenge, _ = authenticate_phone(body, request, db, scope)
    account, person = lock_self(db, current)
    if scope != change_scope(current):
        raise HTTPException(401, "code_expired")
    if not account.phone_key or db.scalar(
        select(Account.account_id).where(Account.phone_key == challenge.phone_key)
    ):
        db.commit()
        raise HTTPException(409, "phone_unavailable")
    account.phone_key = challenge.phone_key
    db.execute(
        delete(DeviceSession).where(
            DeviceSession.account_id == account.account_id,
            DeviceSession.token_key != current[0].token_key,
        )
    )
    db.execute(
        delete(Challenge).where(Challenge.phone_key == digest(request, "review", account.public_id))
    )
    result = profile(account, person)
    db.commit()
    return result
