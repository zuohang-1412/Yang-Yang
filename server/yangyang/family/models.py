from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    String,
    UniqueConstraint,
    func,
    text,
)
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class Invitation(Base):
    __tablename__ = "partner_invitations"
    invitation_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    request_id: Mapped[UUID]
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    intent: Mapped[str] = mapped_column(String(24))
    status: Mapped[str] = mapped_column(String(16), default="pending")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    __table_args__ = (
        CheckConstraint("sender_id <> recipient_id", name="different_partners"),
        UniqueConstraint("sender_id", "request_id", name="unique_partner_request"),
        Index(
            "one_pending_pair",
            func.least(sender_id, recipient_id),
            func.greatest(sender_id, recipient_id),
            unique=True,
            postgresql_where=text("status = 'pending'"),
        ),
    )
