from datetime import datetime
from uuid import UUID, uuid4

from sqlalchemy import (
    JSON,
    CheckConstraint,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    String,
    Text,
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
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    __table_args__ = (
        CheckConstraint("sender_id <> recipient_id", name="different_partners"),
        CheckConstraint(
            "status IN ('pending', 'accepted', 'withdrawn', 'declined', 'expired')",
            name="partner_invitation_status",
        ),
        UniqueConstraint("sender_id", "request_id", name="unique_partner_request"),
        Index(
            "one_pending_pair",
            func.least(sender_id, recipient_id),
            func.greatest(sender_id, recipient_id),
            unique=True,
            postgresql_where=text("status = 'pending'"),
        ),
    )


class Family(Base):
    __tablename__ = "families"
    family_id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    name: Mapped[str] = mapped_column(String(64), default="我们的小家")
    roster_version: Mapped[int] = mapped_column(server_default=text("1"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class Membership(Base):
    __tablename__ = "memberships"
    family_id: Mapped[UUID] = mapped_column(ForeignKey("families.family_id"), primary_key=True)
    person_id: Mapped[UUID] = mapped_column(
        ForeignKey("people.person_id"), primary_key=True, index=True
    )
    __table_args__ = (UniqueConstraint("member_ref", name="uq_memberships_member_ref"),)
    member_ref: Mapped[UUID] = mapped_column(server_default=func.gen_random_uuid())
    manages_roster: Mapped[bool] = mapped_column(default=False)
    grants_name: Mapped[bool] = mapped_column(server_default="false")
    departures: Mapped[dict] = mapped_column(JSON, server_default="{}")
    calendar: Mapped[dict] = mapped_column(JSON, server_default="{}")
    sample: Mapped[dict] = mapped_column(JSON, server_default="{}")
    delegate_ref: Mapped[UUID | None] = mapped_column(
        ForeignKey("memberships.member_ref", name="fk_delegate")
    )
    joined_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class Partnership(Base):
    """一条无序关系，双方都必须属于同一个家庭。"""

    __tablename__ = "partnerships"
    first_id: Mapped[UUID] = mapped_column(primary_key=True)
    second_id: Mapped[UUID] = mapped_column(primary_key=True)
    family_id: Mapped[UUID] = mapped_column(index=True)
    invitation_id: Mapped[UUID] = mapped_column(
        ForeignKey("partner_invitations.invitation_id"), unique=True
    )
    first_stopped: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    second_stopped: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    confirmed_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now()
    )
    __table_args__ = (
        CheckConstraint("first_id < second_id", name="ordered_partners"),
        ForeignKeyConstraint(
            ["family_id", "first_id"], ["memberships.family_id", "memberships.person_id"]
        ),
        ForeignKeyConstraint(
            ["family_id", "second_id"], ["memberships.family_id", "memberships.person_id"]
        ),
    )


class PersonalLabel(Base):
    __tablename__ = "member_labels"
    family_id: Mapped[UUID] = mapped_column(primary_key=True)
    viewer_id: Mapped[UUID] = mapped_column(primary_key=True)
    target_id: Mapped[UUID] = mapped_column(primary_key=True)
    label: Mapped[str] = mapped_column(String(24))
    __table_args__ = (
        ForeignKeyConstraint(
            ["family_id", "viewer_id"],
            ["memberships.family_id", "memberships.person_id"],
            ondelete="CASCADE",
        ),
        ForeignKeyConstraint(
            ["family_id", "target_id"],
            ["memberships.family_id", "memberships.person_id"],
            ondelete="CASCADE",
        ),
        CheckConstraint("viewer_id <> target_id", name="label_for_another_member"),
        CheckConstraint("length(trim(label))>0", name="nonempty_personal_label"),
    )


class FaceCode(Base):
    __tablename__ = "face_codes"
    digest: Mapped[str] = mapped_column(primary_key=True)
    owner: Mapped[UUID] = mapped_column(ForeignKey("accounts.account_id"))
    receiver: Mapped[UUID | None] = mapped_column(ForeignKey("accounts.account_id"))
    deadline: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    closed: Mapped[bool] = mapped_column(default=False)


class MediaGrant:
    shared_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=func.now())
    asset: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    sender: Mapped[UUID]
    recipient: Mapped[UUID]
    device: Mapped[UUID]
    target: Mapped[UUID]
    version: Mapped[int]
    access: Mapped[str] = mapped_column(Text)
    digest: Mapped[str] = mapped_column(Text)
    size: Mapped[int]
    preview: Mapped[bytes]
    original: Mapped[bytes] = mapped_column(deferred=True)


class RecordMedia(MediaGrant):
    record: Mapped[UUID | None]
    record_time: Mapped[str | None] = mapped_column(String(40))


class PhotoGrant(RecordMedia, Base):
    source_digest: Mapped[str | None] = mapped_column(String(64))
    approval_stamp: Mapped[str | None] = mapped_column(String(64))
    __tablename__ = "photo_grants"


class VideoGrant(RecordMedia, Base):
    __tablename__ = "video_grants"


class CoupleGrant(MediaGrant, Base):
    __tablename__ = "couple_grants"
    relation: Mapped[UUID]


class CoupleRetry(Base):
    __tablename__ = "couple_retries"
    request_id: Mapped[UUID] = mapped_column(primary_key=True)
    asset: Mapped[UUID] = mapped_column(ForeignKey("couple_grants.asset"))


class ArchiveMark(Base):
    __tablename__ = "personal_archive"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("people.person_id", ondelete="CASCADE"), primary_key=True
    )
    story: Mapped[UUID] = mapped_column(primary_key=True)
    archived: Mapped[bool]
    version: Mapped[int]


class GiftCopy(Base):
    __tablename__ = "gift_copies"
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    owner: Mapped[UUID] = mapped_column(ForeignKey("people.person_id", ondelete="CASCADE"))
    title: Mapped[str] = mapped_column(String(100))
    accepted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    removed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # The sealed text copy lists the creator and every protected subject.
    body: Mapped[str | None] = mapped_column(Text)
    byline: Mapped[str | None] = mapped_column(String(100))
    subjects: Mapped[list | None] = mapped_column(JSON)
    exporters: Mapped[list | None] = mapped_column(JSON)


class WeddingVote(Base):
    """每次邀请下双方各有一票，版本只跟随本人的修改。"""

    __tablename__ = "wedding_votes"
    relation: Mapped[UUID] = mapped_column(
        ForeignKey("partner_invitations.invitation_id", ondelete="CASCADE"), primary_key=True
    )
    voter: Mapped[UUID] = mapped_column(primary_key=True)
    day: Mapped[str] = mapped_column(String(10))
    revision: Mapped[int]


class DailyChoice(Base):
    __tablename__ = "daily_choice"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    day: Mapped[str] = mapped_column(String(10), primary_key=True)
    member: Mapped[UUID] = mapped_column(primary_key=True)
    # Empty is a terminal skip, including withdrawal after answering.
    author: Mapped[UUID]
    recipient: Mapped[UUID]
    answer: Mapped[bytes]


class QuestionAccess(Base):
    __tablename__ = "question_access"
    ref: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    relation: Mapped[UUID]
    day: Mapped[str] = mapped_column(String(10))
    actor: Mapped[UUID]
    action: Mapped[str] = mapped_column(String(16))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class CoupleWish(Base):
    __tablename__ = "couple_wish"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    peer: Mapped[UUID]
    sealed: Mapped[bytes]
    planned: Mapped[str]
    done: Mapped[str]
    author_story: Mapped[UUID | None]
    peer_story: Mapped[UUID | None]
    proposed_by: Mapped[UUID | None]
    revision: Mapped[int] = mapped_column(default=0)
    author_revision: Mapped[int] = mapped_column(default=0)
    peer_revision: Mapped[int] = mapped_column(default=0)
    author_version: Mapped[int] = mapped_column(default=0)
    peer_version: Mapped[int] = mapped_column(default=0)


class CoupleNote(Base):
    __tablename__ = "couple_note"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    peer: Mapped[UUID]
    reply: Mapped[UUID | None]
    voice: Mapped[bytes | None] = mapped_column(deferred=True)
    sealed: Mapped[bytes | None]
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class Seedling(Base):
    __tablename__ = "seedling"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    first: Mapped[str]
    second: Mapped[str]
    decorated: Mapped[bool]
    revision: Mapped[int]
    first_revision: Mapped[int]
    second_revision: Mapped[int]


class Appointment(Base):
    __tablename__ = "appointment"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    recipient: Mapped[UUID]
    kind: Mapped[str]
    due: Mapped[int]
    mode: Mapped[str]
    revision: Mapped[int]
    author_sent: Mapped[bool]
    recipient_sent: Mapped[bool]


class CheckIn(Base):
    __tablename__ = "check_in"
    relation: Mapped[UUID] = mapped_column(primary_key=True)
    ticket: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    recipient: Mapped[UUID]
    sent: Mapped[int]
    payload: Mapped[bytes]
    stopped: Mapped[bool]
    location: Mapped[bytes | None]


class CheckInAudit(Base):
    __tablename__ = "check_in_audit"
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    relation: Mapped[UUID]
    ticket: Mapped[UUID]
    actor: Mapped[UUID]
    event: Mapped[str]
    at: Mapped[int]


class MonthlyEvent(Base):
    __tablename__ = "monthly_event"
    id: Mapped[int] = mapped_column(primary_key=True)
    relation: Mapped[UUID]
    actor: Mapped[UUID]
    source: Mapped[str]
    event: Mapped[str]
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=func.now())


class EventPost(Base):
    __tablename__ = "event_post"
    id: Mapped[int] = mapped_column(primary_key=True)
    thread: Mapped[UUID] = mapped_column(index=True)
    actor: Mapped[UUID]
    operation: Mapped[UUID]
    action: Mapped[str]
    sealed: Mapped[bytes]
    photo: Mapped[bytes]
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    __table_args__ = (UniqueConstraint("thread", "actor", "operation"),)
