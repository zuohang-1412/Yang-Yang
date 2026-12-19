from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    String,
    UniqueConstraint,
    func,
)
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class CareGrant(Base):
    __tablename__ = "care_grants"
    grant_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    elder_id: Mapped[UUID]
    link_invitation_id: Mapped[UUID] = mapped_column(ForeignKey("elder_invitations.invitation_id"))
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    request_id: Mapped[UUID]
    category: Mapped[str] = mapped_column(String(12))
    access: Mapped[str] = mapped_column(String(12))
    starts_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ends_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    status: Mapped[str] = mapped_column(String(12), default="pending")
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        ForeignKeyConstraint(
            ["family_id", "child_id", "elder_id"],
            ["elder_links.family_id", "elder_links.child_id", "elder_links.elder_id"],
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
    recorded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    __table_args__ = (UniqueConstraint("author_id", "request_id", name="care_sample_once"),)
