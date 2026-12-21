import hashlib
import hmac
import secrets
from datetime import timedelta

from fastapi import HTTPException
from sqlalchemy import func, select

from .models import Account


def derive(password: str, salt: bytes) -> bytes:
    return hashlib.scrypt(
        password.encode(), salt=salt, n=2**15, r=8, p=3, dklen=32, maxmem=64 * 1024 * 1024
    )


def hash_password(password: str) -> bytes:
    salt = secrets.token_bytes(16)
    return b"v1" + salt + derive(password, salt)


def verify_password(db, account: Account | None, password: str):
    """Caller holds the account row lock. Check before mutating any other state."""
    now = db.scalar(select(func.clock_timestamp()))
    if account and account.locked_until and account.locked_until > now:
        raise HTTPException(429, "login_limited")
    stored = account.password_hash if account and account.active else None
    if not stored:
        # Keep the same password work for unknown, disabled and legacy SMS-only users.
        derive(password, bytes(16))
        raise HTTPException(401, "invalid_login")
    salt = stored[2:18]
    legacy = stored.startswith(b"v0")
    candidate = (
        hashlib.scrypt(password.encode(), salt=salt, n=16384, r=8, p=1)
        if legacy
        else derive(password, salt)
    )
    if not hmac.compare_digest(candidate, stored[18:]):
        account.failed_attempts += 1
        if account.failed_attempts >= 5:
            account.locked_until = now + timedelta(minutes=5)
            account.failed_attempts = 0
        db.commit()
        raise HTTPException(401, "invalid_login")
    if legacy:
        account.password_hash = hash_password(password)
    account.failed_attempts = 0
    account.locked_until = None
