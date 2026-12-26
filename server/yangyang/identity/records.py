"""Account-owned records. Family sharing continues through per-item grants."""

from base64 import b64decode, b64encode
from binascii import Error
from hashlib import sha256
from json import JSONDecodeError, dumps, loads
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import JSON, ForeignKey, String, Text, delete, select, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base

from .api import DB, Current, lock_self
from .schema import Model, Problem

router = APIRouter(prefix="/v1/me/records", responses={422: {"model": Problem}})
kind_type = Literal["diary", "todos"]
block_size = 131072
video_limit = 50 * 1024 * 1024


class PrivateRecord(Base):
    __tablename__ = "private_records"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    kind: Mapped[str] = mapped_column(String(5), primary_key=True)
    record: Mapped[UUID] = mapped_column(primary_key=True)
    version: Mapped[int]
    payload: Mapped[str] = mapped_column(Text)
    video: Mapped[str] = mapped_column(String(64))


class MaskSubject(Base):
    __tablename__ = "mask_subjects"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    digest: Mapped[str] = mapped_column(String(64), primary_key=True)
    subject: Mapped[str] = mapped_column(String(100), primary_key=True)


class PhotoProtection(Base):
    __tablename__ = "photo_protection"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    digest: Mapped[str] = mapped_column(String(64), primary_key=True)
    thumbnail: Mapped[str] = mapped_column(String(64))
    subjects: Mapped[list] = mapped_column(JSON)
    # Decisions are bound to sender, recipient and verified guardian version.
    approvals: Mapped[dict] = mapped_column(JSON)


def protected_tags(db, tags):
    # Only known adult memberships are ordinary labels. Unknown historic
    # references stay protected even after a departure or an account binding.
    from yangyang.family.admin import adult
    from yangyang.family.models import Membership

    refs = []
    for key in tags:
        try:
            refs.append(UUID(key.split(":")[-1]))
        except ValueError:
            continue
    adults = {
        f"member:{m.family_id}:{m.member_ref}"
        for m in db.scalars(select(Membership).where(Membership.member_ref.in_(refs)))
        if adult(db, m)
    }
    return set(tags) - adults


def protect_photo(db, owner, data, *, video=""):
    tags = data.get("journalPeople") or {}
    subject = data.get("memberKey")
    if not (video or data.get("photo")) or (not tags and subject is None):
        return
    if not isinstance(tags, dict) or any(len(k) > 100 for k in tags):
        raise HTTPException(422, "invalid_record")
    if subject is not None:
        if not isinstance(subject, str) or len(subject) > 100:
            raise HTTPException(422, "invalid_record")
        tags = {**tags, subject: True}
    try:
        digest = video or sha256(b64decode(data["photo"], validate=True)).hexdigest()
    except (TypeError, ValueError):
        raise HTTPException(422, "invalid_record") from None
    if not video:
        # The legacy preview flow deliberately skips adults. Redaction must
        # retain them across copies and later removals, independently of it.
        db.execute(
            insert(MaskSubject)
            .values([{"owner": owner, "digest": digest, "subject": tag} for tag in tags])
            .on_conflict_do_nothing()
        )
        tags = protected_tags(db, tags)
        if not tags:
            return
    policy = db.get(PhotoProtection, (owner, digest), with_for_update=True)
    if not policy:
        from yangyang.family.photos import preview

        thumbnail = (
            video or sha256(preview(b64decode(data["photo"]), protection_only=True)).hexdigest()
        )
        policy = PhotoProtection(
            thumbnail=thumbnail, owner=owner, digest=digest, subjects=[], approvals={}
        )
        db.add(policy)
    if set(tags).difference(policy.subjects):
        policy.subjects = sorted(set(policy.subjects).union(tags))
        policy.approvals = {}
        db.flush()


class PrivateVideoBlock(Base):
    __tablename__ = "private_video_blocks"
    owner: Mapped[UUID] = mapped_column(
        ForeignKey("accounts.account_id", ondelete="CASCADE"), primary_key=True
    )
    record: Mapped[UUID] = mapped_column(primary_key=True)
    video: Mapped[str] = mapped_column(String(64), primary_key=True)
    part: Mapped[int] = mapped_column(primary_key=True)
    data: Mapped[bytes]


class RecordKey(Model):
    kind: kind_type
    record: UUID


class RecordStamp(RecordKey):
    version: int
    deleted: bool


class RecordIndex(Model):
    items: list[RecordStamp]


class RecordUpdate(RecordKey):
    version: int = Field(ge=0)
    payload: str = Field(max_length=5_650_000)


class RecordChanges(Model):
    items: list[RecordUpdate] = Field(min_length=1, max_length=100)
    importing: bool


class VideoBlockKey(Model):
    record: UUID
    video: str = Field(pattern="^[a-f0-9]{64}$")
    part: int = Field(ge=0, lt=400)


class VideoBlockData(Model):
    data: str = Field(min_length=4, max_length=174764)


class VideoBlockWrite(VideoBlockKey, VideoBlockData):
    pass


def stamp(row: PrivateRecord) -> RecordStamp:
    return RecordStamp(
        kind=row.kind, record=row.record, version=row.version, deleted=not row.payload
    )


@router.get("", operation_id="privateRecordIndex")
def record_index(current: Current, db: DB) -> RecordIndex:
    rows = db.execute(
        select(
            PrivateRecord.kind,
            PrivateRecord.record,
            PrivateRecord.version,
            (PrivateRecord.payload == "").label("deleted"),
        ).where(PrivateRecord.owner == current[1].account_id)
    )
    return RecordIndex(items=[RecordStamp(**r._mapping) for r in rows])


@router.post("/read", operation_id="readPrivateRecord")
def read_record(body: RecordKey, current: Current, db: DB) -> RecordUpdate:
    row = db.get(PrivateRecord, (current[1].account_id, body.kind, body.record))
    if row is None:
        raise HTTPException(404, "record_missing")
    return RecordUpdate(kind=row.kind, record=row.record, version=row.version, payload=row.payload)


def validate_payload(db, owner, account, update, previous):
    if not update.payload:
        return ""
    try:
        data = loads(update.payload)
        if not isinstance(data, dict):
            raise TypeError()
        for field, limit in (
            ("_privateDraft", 500 if update.kind == "diary" else 120),
            ("_assignmentDraft", 48 if update.kind == "todos" else 0),
        ):
            draft = data.get(field)
            if draft is not None and (not isinstance(draft, str) or not 0 < len(draft) <= limit):
                raise ValueError()
        if update.kind == "todos":
            if (
                not isinstance(data.get("title"), str)
                or not 0 < len(data["title"]) <= 120
                or any(
                    type(data.get(k)) is not int
                    for k in ("due_ms", "mine", "peer", "deleted_ms", "days")
                )
                or data["days"] not in (7, 30)
                or not isinstance(data.get("past"), str)
            ):
                raise ValueError()
            return ""
        if data.get("author") != account.public_id or not isinstance(data.get("body"), str):
            raise ValueError()
        title = data.get("title", "")
        if not isinstance(title, str) or len(title) > 60 or "\r" in title or "\n" in title:
            raise ValueError()
        video = data.get("video", "")
        if not video or video == previous:
            return video
        size = data["videoBytes"]
        if type(size) is not int or not 12 <= size <= video_limit:
            raise ValueError()
        blocks = db.execute(
            select(PrivateVideoBlock.part, PrivateVideoBlock.data)
            .where(
                PrivateVideoBlock.owner == owner,
                PrivateVideoBlock.record == update.record,
                PrivateVideoBlock.video == video,
            )
            .order_by(PrivateVideoBlock.part)
            .execution_options(yield_per=8)
        )
        digest = sha256()
        length = 0
        for expected, (part, raw) in enumerate(blocks):
            if expected != part or len(raw) != min(block_size, size - length):
                raise ValueError()
            length += len(raw)
            digest.update(raw)
        if length != size or digest.hexdigest() != video:
            raise HTTPException(409, "video_incomplete")
        return video
    except (JSONDecodeError, KeyError, TypeError, ValueError):
        raise HTTPException(422, "invalid_record") from None


def withdraw_shares(db, current, records):
    from yangyang.family.life import LifeCopy
    from yangyang.family.models import Membership, PhotoGrant, VideoGrant

    # Both text and media uploads lock the author's account before issuing grants.
    # A record UUID alone cannot identify the author, even within a single family.
    own = select(Membership.member_ref).where(Membership.person_id == current[2].person_id)
    db.execute(delete(LifeCopy).where(LifeCopy.sender.in_(own), LifeCopy.record.in_(records)))
    for grant in (PhotoGrant, VideoGrant):
        db.execute(
            update(grant)
            .where(grant.sender.in_(own), grant.record.in_(records), grant.access != "revoked")
            .values(access="revoked", original=b"", preview=b"", version=grant.version + 1)
        )


@router.put("", operation_id="writePrivateRecords")
def write_records(body: RecordChanges, current: Current, db: DB) -> RecordIndex:
    account, _ = lock_self(db, current)
    owner = account.account_id
    keys = {(item.kind, item.record) for item in body.items}
    if len(keys) != len(body.items) or sum(len(r.payload) for r in body.items) > 12_000_000:
        raise HTTPException(422, "invalid_record")
    results = []
    withdrawn = set()
    for item in body.items:
        row = db.get(PrivateRecord, (owner, item.kind, item.record))
        if row is not None and row.payload and item.payload and not body.importing:
            # Older clients can edit the parent record without knowing about
            # its private draft. An explicit null is the new client's removal.
            before = loads(row.payload)
            try:
                next_data = loads(item.payload)
            except ValueError:
                raise HTTPException(422, "invalid_record") from None
            if isinstance(next_data, dict):
                carried = False
                for field in ("_privateDraft", "_assignmentDraft"):
                    if field in before and field not in next_data:
                        next_data[field] = before[field]
                        carried = True
                if carried:
                    item = item.model_copy(update={"payload": dumps(next_data, ensure_ascii=False)})
        if row is not None and (body.importing or row.payload == item.payload):
            results.append(stamp(row))
            continue
        if item.version != (row.version if row else 0) or (row is not None and not row.payload):
            raise HTTPException(409, "record_changed")
        video = validate_payload(db, owner, account, item, row.video if row else "")
        if row is None:
            row = PrivateRecord(owner=owner, kind=item.kind, record=item.record, version=0)
            db.add(row)
        if item.kind == "diary" and row.video and row.payload:
            protect_photo(db, owner, loads(row.payload), video=row.video)
        row.version += 1
        row.payload = item.payload
        row.video = video
        if item.kind == "diary":
            if item.payload:
                protect_photo(db, owner, loads(item.payload))
                if video:
                    protect_photo(db, owner, loads(item.payload), video=video)
            if not item.payload or loads(item.payload).get("trashedAt") is not None:
                withdrawn.add(item.record)
            db.execute(
                delete(PrivateVideoBlock).where(
                    PrivateVideoBlock.owner == owner,
                    PrivateVideoBlock.record == item.record,
                    PrivateVideoBlock.video != video,
                )
            )
        results.append(stamp(row))
    if withdrawn:
        withdraw_shares(db, current, withdrawn)
    db.commit()
    return RecordIndex(items=results)


@router.put("/video", operation_id="writePrivateVideoBlock", status_code=204)
def write_video_block(body: VideoBlockWrite, current: Current, db: DB):
    account, _ = lock_self(db, current)
    owner = account.account_id
    row = db.get(PrivateRecord, (owner, "diary", body.record))
    try:
        data = b64decode(body.data, validate=True)
        if not 0 < len(data) <= block_size:
            raise ValueError()
    except (Error, ValueError):
        raise HTTPException(422, "invalid_record") from None
    key = (owner, body.record, body.video, body.part)
    saved = db.get(PrivateVideoBlock, key)
    if saved is not None and saved.data == data:
        return
    if row is not None:
        raise HTTPException(409, "record_changed")
    other_clip = db.scalar(
        select(PrivateVideoBlock.part)
        .where(
            PrivateVideoBlock.owner == owner,
            PrivateVideoBlock.record == body.record,
            PrivateVideoBlock.video != body.video,
        )
        .limit(1)
    )
    if other_clip is not None:
        raise HTTPException(409, "record_changed")
    if saved is None:
        db.add(
            PrivateVideoBlock(
                owner=owner, record=body.record, video=body.video, part=body.part, data=data
            )
        )
    else:
        saved.data = data
    db.commit()


@router.post("/video", operation_id="readPrivateVideoBlock")
def read_video_block(body: VideoBlockKey, current: Current, db: DB) -> VideoBlockData:
    owner = current[1].account_id
    row = db.get(PrivateRecord, (owner, "diary", body.record))
    if row is None or row.video != body.video:
        raise HTTPException(404, "record_missing")
    block = db.get(PrivateVideoBlock, (owner, body.record, body.video, body.part))
    if block is None:
        raise HTTPException(404, "record_missing")
    return VideoBlockData(data=b64encode(block.data).decode("ascii"))


class RecordOverviewWindow(Model):
    start_ms: int
    end_ms: int


class RecordOverviewTask(Model):
    record: UUID
    title: str
    due_ms: int
    past: str


class RecordOverviewDiary(Model):
    subject: str
    when: str
    appointment: bool


class RecordOverview(Model):
    today_tasks: int
    tasks: list[RecordOverviewTask]
    recent: list[RecordOverviewDiary]


@router.post("/overview", operation_id="privateRecordOverview")
def overview(body: RecordOverviewWindow, current: Current, db: DB) -> RecordOverview:
    from uuid import NAMESPACE_URL, uuid5

    from sqlalchemy import BigInteger, cast, func, or_
    from sqlalchemy.dialects.postgresql import JSONB

    from yangyang.family.models import ArchiveMark

    start, end = body.start_ms, body.end_ms
    if not 0 < end - start <= 26 * 60 * 60 * 1000:
        raise HTTPException(422, "invalid_date")
    account, person = current[1], current[2]
    fields = cast(func.nullif(PrivateRecord.payload, ""), JSONB)
    scope = (PrivateRecord.owner == account.account_id, PrivateRecord.payload != "")
    due = cast(fields["due_ms"].astext, BigInteger)
    tasks = db.execute(
        select(
            PrivateRecord.record,
            fields["title"].astext,
            due,
            fields["past"].astext,
            func.count().over(),
        )
        .where(
            *scope,
            PrivateRecord.kind == "todos",
            fields["deleted_ms"].astext == "0",
            fields["mine"].astext == "0",
            fields["peer"].astext == "0",
            or_(due == 0, due.between(start, end - 1)),
        )
        .order_by(due, PrivateRecord.record)
        .limit(3)
    ).all()
    archived = set(
        db.scalars(
            select(ArchiveMark.story).where(
                ArchiveMark.owner == person.person_id, ArchiveMark.archived
            )
        )
    )
    when = func.coalesce(fields["occurredAt"].astext, fields["time"].astext)
    rows = db.execute(
        select(
            PrivateRecord.record,
            fields["subject"].astext,
            when,
            fields["date"].astext,
        )
        .where(
            *scope,
            PrivateRecord.kind == "diary",
            fields["journalFamily"].astext.is_(None),
            fields["trashedAt"].astext.is_(None),
            when.is_not(None),
        )
        .order_by(when.desc(), PrivateRecord.record)
        .execution_options(yield_per=32)
    )
    recent = []
    for record, subject, date, appointment in rows:
        if uuid5(NAMESPACE_URL, f"yangyang/personal/{account.public_id}/{record}") in archived:
            continue
        recent.append(
            RecordOverviewDiary(
                subject=subject or "自己", when=date, appointment=appointment == "true"
            )
        )
        if len(recent) == 2:
            break
    return RecordOverview(
        today_tasks=tasks[0][4] if tasks else 0,
        tasks=[
            RecordOverviewTask(record=key, title=title, due_ms=due_ms, past=past)
            for key, title, due_ms, past, _ in tasks
        ],
        recent=recent,
    )
