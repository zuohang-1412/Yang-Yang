from datetime import date, datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    JSON,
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
    authorization_ref: Mapped[UUID] = mapped_column(server_default=func.gen_random_uuid())
    suspended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    child_id: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"), primary_key=True)
    account_id: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id"), primary_key=True, index=True
    )
    role: Mapped[str] = mapped_column(String(16))
    starts_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    ends_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        UniqueConstraint("authorization_ref", name="unique_management_authorization"),
        CheckConstraint(
            "suspended_at IS NULL OR (role='joint' AND suspended_at >= starts_at)",
            name="suspend_joint_only",
        ),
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
    transfer: Mapped[dict | None] = mapped_column(JSON)
    handover: Mapped[dict | None] = mapped_column(JSON)
    child_id: Mapped[UUID] = mapped_column(ForeignKey("people.person_id"), primary_key=True)
    created_by: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    # 建档时若已知的出生日期。本轮只由虚构样本提供，不能用作档案标识或合并依据。
    birth_date: Mapped[date | None]
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class SoloStart(Base):
    """首次建家同意仅限本人。提交成功后绑定原家庭，供重试和权限核对。"""

    __tablename__ = "solo_starts"
    consent_id: Mapped[UUID] = mapped_column(primary_key=True)
    account_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    granted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    family_id: Mapped[UUID | None] = mapped_column(ForeignKey("families.family_id"), unique=True)


class RegistrationConsent(Base):
    """本机模拟核验通过的单次建档授权，不能用于其他家庭或长期监护资格。"""

    __tablename__ = "child_registration_consents"
    consent_id: Mapped[UUID] = mapped_column(primary_key=True)
    family_id: Mapped[UUID] = mapped_column(ForeignKey("families.family_id"), index=True)
    account_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    granted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    used_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    request_id: Mapped[UUID | None]
    child_id: Mapped[UUID | None] = mapped_column(ForeignKey("people.person_id"), unique=True)
    __table_args__ = (
        UniqueConstraint("account_id", "request_id", name="unique_child_registration_request"),
        CheckConstraint(
            "(request_id IS NULL AND used_at IS NULL AND child_id IS NULL) OR (request_id IS NOT NULL AND used_at IS NOT NULL AND child_id IS NOT NULL)",
            name="child_registration_consumed",
        ),
    )


class ParentLink(Base):
    __tablename__ = "parent_links"
    family_id: Mapped[UUID] = mapped_column(primary_key=True)
    child_id: Mapped[UUID] = mapped_column(primary_key=True)
    parent_id: Mapped[UUID] = mapped_column(primary_key=True)
    role: Mapped[str] = mapped_column(String(8))
    confirmed_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now()
    )
    __table_args__ = (
        CheckConstraint("child_id <> parent_id", name="distinct_child_and_parent"),
        CheckConstraint("role IN ('father','mother')", name="parent_role"),
        ForeignKeyConstraint(
            ["family_id", "child_id"], ["memberships.family_id", "memberships.person_id"]
        ),
        ForeignKeyConstraint(
            ["family_id", "parent_id"], ["memberships.family_id", "memberships.person_id"]
        ),
    )


class ParentInvitation(Base):
    """每份申请固定一个家庭、孩子、发送人、接收人和用途。"""

    __tablename__ = "parent_invitations"
    invitation_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    request_id: Mapped[UUID]
    family_id: Mapped[UUID]
    child_id: Mapped[UUID]
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    kind: Mapped[str] = mapped_column(String(16))
    status: Mapped[str] = mapped_column(String(16), default="pending")
    at_registration: Mapped[bool] = mapped_column(default=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recipient_agreed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    confirmed_role: Mapped[str | None] = mapped_column(String(8))
    __table_args__ = (
        ForeignKeyConstraint(
            ["family_id", "child_id"], ["memberships.family_id", "memberships.person_id"]
        ),
        UniqueConstraint("sender_id", "request_id", name="unique_parent_request"),
        CheckConstraint("sender_id <> recipient_id", name="distinct_adults"),
        CheckConstraint("kind IN ('parent','joint_basic')", name="parent_invitation_purpose"),
        CheckConstraint(
            "status IN ('pending','accepted','withdrawn','declined','expired','stale')",
            name="parent_invitation_status",
        ),
        CheckConstraint("confirmed_role IN ('mother','father')", name="confirmed_parent_role"),
        Index(
            "one_pending_parent_action",
            "family_id",
            "child_id",
            "recipient_id",
            unique=True,
            postgresql_where=text("status='pending'"),
        ),
    )


class JointReviewer(Base):
    """邀请发出时冻结的监护人及资格版本。收到代管邀请和以监护人身份审批分别记录。"""

    __tablename__ = "joint_reviewers"
    invitation_id: Mapped[UUID] = mapped_column(
        ForeignKey("parent_invitations.invitation_id"), primary_key=True
    )
    account_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), primary_key=True)
    version: Mapped[int]
    approved: Mapped[bool | None]
    reviewed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        CheckConstraint("(approved IS NULL) = (reviewed_at IS NULL)", name="joint_decision_time"),
    )


class ChildReviewCase(Base):
    """未生效的邀请和已生效的授权分别受理。历史案件保留当次引用。"""

    __tablename__ = "child_review_cases"
    case_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    invitation_id: Mapped[UUID | None] = mapped_column(
        ForeignKey("parent_invitations.invitation_id"), unique=True
    )
    authorization_ref: Mapped[UUID | None]
    child_id: Mapped[UUID | None]
    manager_id: Mapped[UUID | None]
    requester_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), index=True)
    request_id: Mapped[UUID]
    reason: Mapped[str] = mapped_column(String(16))
    closed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        UniqueConstraint("authorization_ref", name="unique_authorization_review"),
        UniqueConstraint("requester_id", "request_id", name="unique_child_review_request"),
        CheckConstraint(
            "(reason IN ('unreachable','qualification','declined') AND invitation_id IS NOT NULL "
            "AND authorization_ref IS NULL AND child_id IS NULL AND manager_id IS NULL) OR "
            "(reason='withdrawal' AND invitation_id IS NULL AND authorization_ref IS NOT NULL "
            "AND child_id IS NOT NULL AND manager_id IS NOT NULL)",
            name="review_reason",
        ),
        ForeignKeyConstraint(
            ["child_id", "manager_id"],
            ["child_managers.child_id", "child_managers.account_id"],
            name="review_management",
        ),
    )


class ChildReviewEvent(Base):
    """顺序号也是客户端提交时核对的版本。仅记录步骤，不收真实材料。"""

    __tablename__ = "child_review_events"
    case_id: Mapped[UUID] = mapped_column(
        ForeignKey("child_review_cases.case_id"), primary_key=True
    )
    version: Mapped[int] = mapped_column(primary_key=True)
    request_id: Mapped[UUID | None]
    status: Mapped[str] = mapped_column(String(16))
    recorded_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.clock_timestamp()
    )
    __table_args__ = (
        UniqueConstraint("case_id", "request_id", name="unique_child_review_step"),
        CheckConstraint("version > 0", name="positive_review_version"),
        CheckConstraint(
            "status IN ('submitted','needs_info','supplemented','returned','appealed','closed','revoked','restored')",
            name="review_step",
        ),
        CheckConstraint(
            "(request_id IS NOT NULL) = (status IN ('submitted','supplemented','appealed'))",
            name="review_event_origin",
        ),
    )


class HomeJoin(Base):
    """目标家向本人或代管人发出邀请。代管人选定孩子前不绑定档案。"""

    __tablename__ = "child_home_joins"
    ref: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    family_id: Mapped[UUID] = mapped_column(ForeignKey("families.family_id"))
    roster_version: Mapped[int]
    sender: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    recipient: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    managed: Mapped[bool]
    child_id: Mapped[UUID | None] = mapped_column(ForeignKey("people.person_id"))
    authorization: Mapped[UUID | None]
    status: Mapped[str] = mapped_column(String(16), default="invited")
    expires: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        Index(
            "one_live_join",
            "family_id",
            "recipient",
            "managed",
            unique=True,
            postgresql_where=text("status IN ('invited','review')"),
        ),
    )


class JoinVote(Base):
    __tablename__ = "child_join_votes"
    ref: Mapped[UUID] = mapped_column(ForeignKey("child_home_joins.ref"), primary_key=True)
    account_id: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), primary_key=True)
    version: Mapped[int]
    agreed: Mapped[bool | None]


class GrowthEntry(Base):
    fact: Mapped[str] = mapped_column(String(64), server_default="")
    __tablename__ = "growth_entries"
    entry_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    member_ref: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref"), index=True)
    author: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    activity: Mapped[str] = mapped_column(String(16))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class GrowthShare(Base):
    reader: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"), primary_key=True)
    __tablename__ = "growth_shares"
    entry_id: Mapped[UUID] = mapped_column(ForeignKey("growth_entries.entry_id"), primary_key=True)
    target: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref"), primary_key=True)
    audience: Mapped[str] = mapped_column(String(64))
    generation: Mapped[int]
    active: Mapped[bool]
    last_ticket: Mapped[str] = mapped_column(String(110))


class ClinicChange(Base):
    __tablename__ = "clinic_changes"
    member_ref: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref"), primary_key=True)
    revision: Mapped[int] = mapped_column(primary_key=True)
    author: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    operation: Mapped[UUID]
    day: Mapped[date | None]
    __table_args__ = (UniqueConstraint("author", "operation"),)


class ToothChange(Base):
    event: Mapped[str] = mapped_column(String(12), server_default="milk")
    __tablename__ = "tooth_changes"
    member_ref: Mapped[UUID] = mapped_column(ForeignKey("memberships.member_ref"), primary_key=True)
    revision: Mapped[int] = mapped_column(primary_key=True)
    author: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    operation: Mapped[UUID]
    source: Mapped[str] = mapped_column(String(3))
    position: Mapped[str] = mapped_column(String(3))
    day: Mapped[date]
    __table_args__ = (UniqueConstraint("author", "operation"),)
