from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    String,
    Text,
    UniqueConstraint,
    func,
    text,
)
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class CareGrant(Base):
    __tablename__ = "care_grants"
    grant_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    elder_id: Mapped[UUID]
    manager_ref: Mapped[UUID | None]
    code_hash: Mapped[str | None] = mapped_column(String(64), unique=True)
    link_invitation_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("elder_invitations.invitation_id")
    )
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    request_id: Mapped[UUID]
    category: Mapped[str] = mapped_column(String(12))
    access: Mapped[str] = mapped_column(String(12))
    checklist: Mapped[str | None] = mapped_column(Text)
    taken_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    history_from: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    starts_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ends_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    status: Mapped[str] = mapped_column(String(12), default="pending")
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        CheckConstraint(
            "(link_invitation_id IS NULL) = (manager_ref IS NOT NULL) AND (code_hash IS NULL OR manager_ref IS NOT NULL)",
            name="care_identity",
        ),
        UniqueConstraint("sender_id", "request_id", name="care_request_once"),
        CheckConstraint("sender_id <> recipient_id", name="care_two_accounts"),
        CheckConstraint("category IN ('sleep','food')", name="care_category"),
        CheckConstraint("access IN ('view','record')", name="care_access"),
        CheckConstraint(
            "status IN ('pending','accepted','declined','expired','revoked','stale')",
            name="care_status",
        ),
        CheckConstraint("ends_at>starts_at", name="care_period"),
    )


class CareSample(Base):
    """只用于核对权限的虚构样本，不能计入日常照护统计。"""

    __tablename__ = "care_samples"
    sample_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    grant_id: Mapped[UUID] = mapped_column(ForeignKey("care_grants.grant_id"), index=True)
    author_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    request_id: Mapped[UUID]
    occurred_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    recorded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    __table_args__ = (UniqueConstraint("author_id", "request_id", name="care_sample_once"),)


class Feeding(Base):
    __tablename__ = "feedings"
    __table_args__ = (UniqueConstraint("author_id", "request_id"),)
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID] = mapped_column(index=True)
    author_id: Mapped[UUID]
    author: Mapped[str]
    request_id: Mapped[UUID]
    target: Mapped[str]
    occurred: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    amount: Mapped[float]
    unit: Mapped[str]
    note: Mapped[str]
    feeder: Mapped[str]
    merged_into: Mapped[str]


class SleepStart(Base):
    __tablename__ = "sleep_starts"
    __table_args__ = (
        UniqueConstraint("author_id", "request_id"),
        Index("one_open_sleep", "child_id", unique=True, postgresql_where=text("ended is null")),
        UniqueConstraint("end_actor", "end_request", name="wake_retry"),
        CheckConstraint("ended >= occurred", name="wake_order"),
    )
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    author_id: Mapped[UUID]
    author: Mapped[str]
    request_id: Mapped[UUID]
    target: Mapped[str]
    occurred: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))

    ended: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    end_recorded: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    end_author: Mapped[str | None]
    end_actor: Mapped[UUID | None]
    end_request: Mapped[UUID | None]
    end_target: Mapped[str | None]


class BowelRecord(Base):
    __tablename__ = "bowel_records"
    __table_args__ = (UniqueConstraint("author_id", "request_id"),)
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID | None]
    child_id: Mapped[UUID]
    author_id: Mapped[UUID]
    author: Mapped[str]
    request_id: Mapped[UUID]
    target: Mapped[str]
    occurred: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    note: Mapped[str]


class MedicationShare(Base):
    __tablename__ = "medication_shares"
    id: Mapped[UUID] = mapped_column(primary_key=True)
    author_id: Mapped[UUID] = mapped_column(primary_key=True)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    target: Mapped[str]
    author: Mapped[str]
    name: Mapped[str | None]
    occurred: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    confirmed: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    withdrawn: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class SleepNote(Base):
    __tablename__ = "sleep_notes"
    actor: Mapped[UUID] = mapped_column(primary_key=True)
    request_id: Mapped[UUID] = mapped_column(primary_key=True)
    sleep_id: Mapped[UUID] = mapped_column(ForeignKey("sleep_starts.id"), index=True)
    author: Mapped[str]
    target: Mapped[str]
    occurred: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    resumed: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class MilkEvent(Base):
    __tablename__ = "milk_events"
    __table_args__ = (UniqueConstraint("author_id", "request_id"),)
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    author_id: Mapped[UUID]
    author: Mapped[str]
    request_id: Mapped[UUID]
    target: Mapped[str]
    occurred: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recorded: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    kind: Mapped[str]
    last_side: Mapped[str]
    left_seconds: Mapped[int]
    right_seconds: Mapped[int]
    left_ml: Mapped[int]
    right_ml: Mapped[int]
    batch: Mapped[str]
    used: Mapped[int]


class Pickup(Base):
    proposed: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __tablename__ = "pickups"
    original: Mapped[str] = mapped_column(Text)
    id: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id", ondelete="CASCADE"))
    family: Mapped[UUID]
    child: Mapped[UUID]
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    place: Mapped[str] = mapped_column(Text)
    active: Mapped[UUID | None]
    pending: Mapped[UUID | None]
    revision: Mapped[int]
    confirmed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    confirmer: Mapped[UUID | None]
    confirmed_by: Mapped[str | None] = mapped_column(Text)


class Enrollment(Base):
    __tablename__ = "enrollment"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    id: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    child: Mapped[UUID]
    authorization: Mapped[UUID]
    kind: Mapped[str] = mapped_column(Text)
    content: Mapped[str] = mapped_column(Text)
    revision: Mapped[int]
    invitation: Mapped[UUID | None]


class Artwork(Base):
    __tablename__ = "artworks"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    id: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    child: Mapped[UUID]
    authorization: Mapped[UUID]
    artist: Mapped[str] = mapped_column(Text)
    recorder: Mapped[str] = mapped_column(Text)
    created: Mapped[str] = mapped_column(Text)
    words: Mapped[str] = mapped_column(Text)
    original: Mapped[str] = mapped_column(Text)
    invitation: Mapped[UUID | None]
    revision: Mapped[int] = mapped_column(server_default=text("0"))
