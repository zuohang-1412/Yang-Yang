from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    String,
    UniqueConstraint,
    func,
    text,
)
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


def invitation_tail(invitation_id: UUID) -> str:
    """仅供双方核对邀请，不用作身份标识或授权凭据。"""
    return invitation_id.hex[-6:].upper()


class ElderInvitation(Base):
    __tablename__ = "elder_invitations"
    invitation_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    role: Mapped[str] = mapped_column(String(28))
    request_id: Mapped[UUID]
    status: Mapped[str] = mapped_column(String(16), default="pending")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        ForeignKeyConstraint(
            ["family_id", "child_id"], ["memberships.family_id", "memberships.person_id"]
        ),
        CheckConstraint(
            "role IN ('maternal_grandmother','maternal_grandfather','paternal_grandfather','paternal_grandmother')",
            name="elder_role",
        ),
        CheckConstraint("sender_id <> recipient_id", name="elder_different_accounts"),
        CheckConstraint(
            "status IN ('pending','accepted','declined','withdrawn','expired','stale')",
            name="elder_invite_state",
        ),
        UniqueConstraint("sender_id", "request_id", name="unique_elder_request"),
        Index(
            "elder_pending_per_child",
            "family_id",
            "child_id",
            "recipient_id",
            unique=True,
            postgresql_where=text("status='pending'"),
        ),
    )


class ElderLink(Base):
    basic_enabled: Mapped[bool] = mapped_column(server_default="true")
    basic_revision: Mapped[int] = mapped_column(server_default="0")
    __tablename__ = "elder_links"
    family_id: Mapped[UUID] = mapped_column(primary_key=True)
    child_id: Mapped[UUID] = mapped_column(primary_key=True)
    elder_id: Mapped[UUID] = mapped_column(primary_key=True)
    invitation_id: Mapped[UUID] = mapped_column(
        ForeignKey("elder_invitations.invitation_id"), unique=True
    )
    confirmed_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now()
    )
    __table_args__ = (
        CheckConstraint("child_id <> elder_id", name="elder_distinct_person"),
        ForeignKeyConstraint(
            ["family_id", "child_id"], ["memberships.family_id", "memberships.person_id"]
        ),
        ForeignKeyConstraint(
            ["family_id", "elder_id"], ["memberships.family_id", "memberships.person_id"]
        ),
    )
