from datetime import datetime
from uuid import UUID

from sqlalchemy import CheckConstraint, DateTime, ForeignKey, Index, String, func, text
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base


class GuardianVerification(Base):
    """核验结果只作用于指定孩子，不从家庭名单、称呼或代管关系推断。"""

    __tablename__ = "guardian_verifications"
    child_id: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"), primary_key=True)
    account_id: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id"), primary_key=True, index=True
    )
    state: Mapped[str] = mapped_column(String(16))
    version: Mapped[int] = mapped_column(default=1)
    verified_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    valid_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        CheckConstraint(
            "state IN ('pending', 'verified', 'suspended', 'revoked')", name="guardian_state"
        ),
        CheckConstraint(
            "state <> 'verified' OR verified_at IS NOT NULL", name="guardian_verified_time"
        ),
        CheckConstraint("version > 0", name="positive_guardian_version"),
    )


class ChildManager(Base):
    __tablename__ = "child_managers"
    child_id: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"), primary_key=True)
    account_id: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id"), primary_key=True, index=True
    )
    role: Mapped[str] = mapped_column(String(16))
    starts_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    ends_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        CheckConstraint("role IN ('primary','joint')", name="manager_role"),
        CheckConstraint("ends_at IS NULL OR ends_at >= starts_at", name="valid_management_period"),
        Index(
            "one_primary_manager",
            "child_id",
            unique=True,
            postgresql_where=text("role = 'primary' AND ends_at IS NULL"),
        ),
    )


class ChildOrigin(Base):
    """建档署名仅用于追溯，不作为监护或代管凭据。"""

    __tablename__ = "child_origins"
    child_id: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"), primary_key=True)
    created_by: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
