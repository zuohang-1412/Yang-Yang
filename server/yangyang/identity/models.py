from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import JSON, DateTime, ForeignKey, String, Text, text
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class Challenge(Base):
    __tablename__ = "sms_challenges"

    phone_key: Mapped[bytes] = mapped_column(primary_key=True)
    challenge_id: Mapped[UUID] = mapped_column(unique=True)
    code_key: Mapped[bytes]
    reassigned: Mapped[bool] = mapped_column(server_default="false")
    attempts: Mapped[int]
    retry_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Account(Base):
    __tablename__ = "accounts"
    migration: Mapped[dict] = mapped_column(JSON, server_default="{}")

    account_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    public_id: Mapped[str] = mapped_column(String(16), unique=True)
    phone_key: Mapped[bytes | None] = mapped_column(unique=True)
    password_hash: Mapped[bytes | None]
    failed_attempts: Mapped[int] = mapped_column(server_default="0")
    locked_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    active: Mapped[bool] = mapped_column(default=True)
    closure_requested_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Person(Base):
    __tablename__ = "people"

    person_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    account_id: Mapped[UUID | None] = mapped_column(ForeignKey("accounts.account_id"), unique=True)
    nickname: Mapped[str] = mapped_column(String(24))
    family_avatar: Mapped[str | None] = mapped_column(String(10))
    family_avatar_photo: Mapped[str | None] = mapped_column(Text)


class DeviceSession(Base):
    scope_id: Mapped[UUID] = mapped_column(unique=True, server_default=text("gen_random_uuid()"))
    __tablename__ = "device_sessions"

    token_key: Mapped[bytes] = mapped_column(primary_key=True)
    account_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    device: Mapped[str] = mapped_column(String(16))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    trusted: Mapped[bool] = mapped_column(server_default="false")
    pair_code: Mapped[str | None] = mapped_column(String(12), unique=True)


class CloudSample(Base):
    __tablename__ = "cloud_samples"
    held: Mapped[bool] = mapped_column(server_default="false")

    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    sample: Mapped[int] = mapped_column(primary_key=True)
    size_bytes: Mapped[int]
    content: Mapped[str]


class CapacityOrder(Base):
    cancelled: Mapped[bool] = mapped_column(server_default="false")
    __tablename__ = "capacity_orders"
    billing: Mapped[dict] = mapped_column(JSON, server_default="{}")
    shares: Mapped[dict] = mapped_column(JSON, server_default="{}")

    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    number: Mapped[int] = mapped_column(primary_key=True)
    receipt: Mapped[str] = mapped_column(String(36), unique=True)
    extra: Mapped[int]
    months: Mapped[int]
    cents: Mapped[int]
    started: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Community(Base):
    __tablename__ = "community_profiles"
    owner: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), primary_key=True)
    public_id: Mapped[str] = mapped_column(unique=True)
    alias: Mapped[str]
    portrait: Mapped[str]
    intro: Mapped[str]


class ModerationRoom(Base):
    __tablename__ = "moderation_rooms"
    id: Mapped[int] = mapped_column(primary_key=True)
    items: Mapped[dict] = mapped_column(JSON)
    roster: Mapped[dict] = mapped_column(JSON)
    events: Mapped[list] = mapped_column(JSON)
    groups: Mapped[dict] = mapped_column(JSON, server_default="{}")
    discussion: Mapped[dict] = mapped_column(JSON, server_default="{}")
