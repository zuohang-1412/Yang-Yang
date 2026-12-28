import base64
import hmac
import io
import os
from datetime import datetime
from hashlib import sha256
from json import loads
from typing import Literal
from uuid import NAMESPACE_URL, UUID, uuid4, uuid5

import av
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import APIRouter, HTTPException, Request
from PIL import Image, ImageOps
from pydantic import Field
from sqlalchemy import func, select
from sqlalchemy.orm import defer

from yangyang.children.api import verified_guardians
from yangyang.children.models import GuardianVerification
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, DeviceSession, Person
from yangyang.identity.records import MaskSubject, PhotoProtection, PrivateRecord, PrivateVideoBlock
from yangyang.identity.schema import Model, Problem

from .admin import adult, members
from .assign import roster
from .elder_models import ElderInvitation, ElderLink
from .models import (
    ArchiveMark,
    CoupleGrant,
    CoupleRetry,
    Family,
    Membership,
    Partnership,
    PhotoGrant,
    VideoGrant,
)
from .redaction import MaskBox, MaskResult, render

router = APIRouter(
    prefix="/v1/photos", responses={n: {"model": Problem} for n in (401, 403, 409, 422)}
)


class PhotoScope(Model):
    family: UUID
    member: UUID


class PhotoChange(PhotoScope):
    asset: UUID
    target: UUID
    recipient: UUID
    version: int
    access: Literal["preview", "original", "revoked"]
    data: str = Field(max_length=5592408)
    digest: str


class PhotoRead(PhotoScope):
    asset: UUID
    version: int
    kind: Literal["preview", "original"]


class PhotoInfo(Model):
    asset: UUID
    sender: UUID
    target: UUID
    recipient: UUID
    version: int
    access: str
    size: int
    digest: str


class PhotoTarget(Model):
    member: UUID
    target: UUID
    name: str
    device: str


def targets(db, people):
    for ref, pid in people.items():
        p = db.get(Person, pid)
        for session in db.scalars(
            select(DeviceSession).where(
                DeviceSession.account_id == p.account_id,
                DeviceSession.trusted,
                DeviceSession.expires_at > func.clock_timestamp(),
            )
        ):
            yield PhotoTarget(
                member=ref, target=session.scope_id, name=p.nickname, device=session.device
            )


class PhotoBoard(Model):
    here: UUID
    devices: list[PhotoTarget]
    items: list[PhotoInfo]


class PhotoFile(Model):
    data: str
    digest: str
    size: int


def check(body, current, db, *, photo=False):
    if not current[0].trusted:
        raise HTTPException(403, "trusted_device_required")
    db.get(Family, body.family, with_for_update=True)
    people = {m.member_ref: m.person_id for m in members(db, body.family) if adult(db, m)}
    # Only photo grants include independently managed adults.
    # Never promote a former child into the general device directory.
    if photo:
        from .api import require_new_home

        for m in members(db, body.family):
            if m.member_ref in people:
                continue
            person = db.get(Person, m.person_id)
            if not person.account_id or not db.get(Account, person.account_id).active:
                continue
            try:
                require_new_home(db, person)
            except HTTPException as exc:
                if exc.detail != "partner_unavailable":
                    raise
                continue
            people[m.member_ref] = m.person_id
    if people.get(body.member) != current[2].person_id:
        raise HTTPException(403, "membership_required")
    return people


def info(row):
    return PhotoInfo.model_validate(row, from_attributes=True)


@router.post("/list", operation_id="photoBoard")
def board(body: PhotoScope, current: Current, db: DB) -> PhotoBoard:
    return media_board(body, current, db, PhotoGrant)


@router.post("/videos/list", operation_id="videoBoard")
def videos(body: PhotoScope, current: Current, db: DB) -> PhotoBoard:
    return media_board(body, current, db, VideoGrant)


def former_peers(db, family, me):
    pairs = db.scalars(
        select(Partnership).where(
            Partnership.family_id == family,
            Partnership.ended_at.is_not(None),
            (Partnership.first_id == me) | (Partnership.second_id == me),
        )
    )
    return {p.second_id if p.first_id == me else p.first_id for p in pairs}


def media_board(body, current, db, grant):
    people = check(body, current, db, photo=grant is PhotoGrant)
    rows = db.scalars(
        select(grant).where(
            grant.family == body.family,
            (grant.sender == body.member) | (grant.recipient == body.member),
            grant.access != "revoked",
        )
    )
    blocked = former_peers(db, body.family, people[body.member])
    return PhotoBoard(
        here=current[0].scope_id,
        devices=list(targets(db, {k: v for k, v in people.items() if v not in blocked})),
        items=[
            info(r)
            for r in rows
            if r.sender in people
            and r.recipient in people
            and (
                r.sender == body.member
                or (r.target == current[0].scope_id and readable(db, r, people))
            )
        ],
    )


def preview(raw, *, protection_only=False):
    try:
        formats = ["JPEG", "PNG", "WEBP"]
        if protection_only:
            formats.append("GIF")
        with Image.open(io.BytesIO(raw), formats=formats) as image:
            if image.width * image.height > 20000000 or (
                not protection_only and getattr(image, "is_animated", False)
            ):
                raise ValueError
            image.thumbnail((320, 320))
            clean = ImageOps.exif_transpose(image).convert("RGB")
            clean.info.clear()
            out = io.BytesIO()
            clean.save(out, "JPEG", quality=65)
            if out.getvalue() == raw:
                out = io.BytesIO()
                clean.save(out, "PNG")
            return out.getvalue()
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        raise HTTPException(422, "invalid_photo") from None


def cipher(request):
    return AESGCM(hmac.digest(request.app.state.key, b"photo-sync-v1", "sha256"))


def aad(row, kind):
    if isinstance(row, CoupleGrant):
        kind = f"couple/{row.relation}/{row.target}/{kind}"
    return (
        b"video/" if isinstance(row, VideoGrant) else b""
    ) + f"{row.family}/{row.sender}/{row.recipient}/{row.asset}/{kind}/{row.digest}".encode()


@router.post("/change", operation_id="changePhoto")
def change(body: PhotoChange, request: Request, current: Current, db: DB) -> PhotoInfo:
    return media_change(body, request, current, db, PhotoGrant)


BLOCK = 131072
LIMIT = 400 * BLOCK


@router.post("/videos/change", operation_id="changeVideo", openapi_extra={"x-attachment": True})
async def video_change(request: Request, current: Current, db: DB) -> PhotoInfo:
    try:
        body = PhotoChange.model_validate_json(request.headers["x-grant"])
        if body.data or (body.version == 0 and body.access == "revoked"):
            raise ValueError
    except (KeyError, ValueError):
        raise HTTPException(422, "invalid_video") from None
    raw = bytearray()
    cover = body.version == 0 and body.access == "preview"
    limit = 262144 if cover else LIMIT
    async for chunk in request.stream():
        if len(raw) + len(chunk) > limit:
            raise HTTPException(413, "video_size")
        raw.extend(chunk)
    if cover:
        try:
            with Image.open(io.BytesIO(raw), formats=["JPEG"]) as image:
                if (
                    max(image.size) > 320
                    or not raw.endswith(b"\xff\xd9")
                    or sha256(raw).hexdigest() != body.digest
                ):
                    raise ValueError
                image.load()
        except (ValueError, OSError, Image.DecompressionBombError):
            raise HTTPException(422, "invalid_cover") from None
    return media_change(body, request, current, db, VideoGrant, raw)


def playback_copy(raw):
    # Keep the picture and sound without sharing the source container, its
    # location tags or ancillary tracks. Never fall back to sending the original.
    out = io.BytesIO()
    try:
        with (
            av.open(io.BytesIO(raw), format="mov", options={"enable_drefs": "0"}) as source,
            av.open(out, "w", format="mp4") as target,
        ):
            streams = [source.streams.video[0], *source.streams.audio[:1]]
            tracks = {s.index: target.add_stream_from_template(s) for s in streams}
            for stream in streams:
                track = tracks[stream.index]
                track.metadata.clear()
                # Preserve the iPhone HEVC sample entry when remuxing into MP4.
                if stream.type == "video" and stream.codec_context.codec_tag == "hvc1":
                    track.codec_context.codec_tag = "hvc1"
            for packet in source.demux(streams):
                if packet.dts is None:
                    continue
                packet.stream = tracks[packet.stream.index]
                target.mux(packet)
                if out.tell() > LIMIT:
                    raise ValueError
        return out.getvalue()
    except (ValueError, IndexError, av.FFmpegError, OSError):
        raise HTTPException(422, "invalid_video") from None


def video_preview(raw):
    try:
        if raw[4:8] != b"ftyp":
            raise ValueError
        with av.open(io.BytesIO(raw), format="mov", options={"enable_drefs": "0"}) as stream:
            track = stream.streams.video[0]
            if not (0 < track.width * track.height <= 4096 * 2160):
                raise ValueError
            frame = next(stream.decode(track))
            image = frame.to_image()
            image.thumbnail((320, 320))
            out = io.BytesIO()
            image.save(out, "JPEG")
            return out.getvalue()
    except (ValueError, IndexError, StopIteration, av.FFmpegError, OSError):
        raise HTTPException(422, "invalid_video") from None


def media_change(
    body,
    request,
    current,
    db,
    grant,
    payload=None,
    *,
    record=None,
    record_time=None,
    source_digest=None,
    approval_stamp=None,
):
    if grant is not VideoGrant and record is None and body.access != "revoked":
        account, _ = lock_self(db, current)
        if protection(db, account.account_id, body.digest):
            raise HTTPException(403, "photo_protected")
    people = check(body, current, db, photo=grant is PhotoGrant)
    row = db.get(grant, body.asset, with_for_update=True)
    if (
        row
        and grant is PhotoGrant
        and body.access != "revoked"
        and (row.source_digest, row.approval_stamp) != (source_digest, approval_stamp)
    ):
        raise HTTPException(403, "photo_protected")
    if row and record and row.record != record:
        raise HTTPException(409, "stale_photo")
    if row and row.target != body.target:
        raise HTTPException(403, "unavailable")
    if row and (row.family, row.sender, row.recipient) != (
        body.family,
        body.member,
        body.recipient,
    ):
        raise HTTPException(403, "unavailable")
    if body.recipient not in people and body.access != "revoked":
        raise HTTPException(403, "unavailable")
    if (
        row
        and row.version == body.version + 1
        and row.access == body.access
        and row.digest == body.digest
    ):
        return info(row)
    if row:
        if (
            row.version != body.version
            or row.access == "revoked"
            or body.digest != row.digest
            or body.data
            or payload
            or body.access in ("original", "playback")
        ):
            raise HTTPException(409, "stale_photo")
        row.version += 1
        row.access = body.access
        row.original = b""
        if body.access == "revoked":
            row.preview = b""
    else:
        if body.recipient not in people or people[body.recipient] in former_peers(
            db, body.family, people[body.member]
        ):
            raise HTTPException(403, "unavailable")
        if not any(
            t.member == body.recipient and t.target == body.target for t in targets(db, people)
        ):
            raise HTTPException(403, "unavailable")
        if body.version or body.access == "revoked":
            raise HTTPException(409, "stale_photo")
        try:
            raw = payload if payload is not None else base64.b64decode(body.data, validate=True)
        except ValueError:
            raise HTTPException(422, "invalid_photo") from None
        if (
            len(raw) > (LIMIT if grant is VideoGrant else 4194304)
            or sha256(raw).hexdigest() != body.digest
        ):
            raise HTTPException(422, "invalid_photo")
        # Family lock serializes retries across page changes and process restarts.
        if grant is CoupleGrant:
            existing = db.scalar(
                select(grant).where(
                    grant.family == body.family,
                    grant.relation == body.relation,
                    grant.sender == body.member,
                    grant.recipient == body.recipient,
                    grant.target == body.target,
                    grant.digest == body.digest,
                    grant.access == "preview",
                )
            )
            if existing:
                result = info(existing)
                db.add(CoupleRetry(request_id=body.asset, asset=existing.asset))
                db.commit()
                return result
        row = grant(
            asset=body.asset,
            family=body.family,
            sender=body.member,
            recipient=body.recipient,
            target=body.target,
            device=current[0].scope_id,
            version=1,
            access=body.access,
            digest=body.digest,
            size=len(raw),
            original=b"",
        )

        if grant is CoupleGrant:
            row.relation = body.relation
        elif record is not None:
            row.record = record
            row.record_time = record_time

        if grant is PhotoGrant:
            row.source_digest = source_digest
            row.approval_stamp = approval_stamp

        def seal(kind, data):
            nonce = os.urandom(12)
            return nonce + cipher(request).encrypt(nonce, data, aad(row, kind))

        row.preview = seal(
            "preview",
            video_preview(raw)
            if grant is VideoGrant and body.access in ("original", "playback")
            else raw
            if approval_stamp
            else preview(raw),
        )
        if body.access in ("original", "playback"):
            row.original = (
                b"".join(
                    seal(f"part-{i // BLOCK}", bytes(raw[i : i + BLOCK]))
                    for i in range(0, len(raw), BLOCK)
                )
                if grant is VideoGrant
                else seal("original", raw)
            )
        db.add(row)
    result = info(row)
    db.commit()
    return result


@router.post("/read", operation_id="readPhotoFile")
def read(body: PhotoRead, request: Request, current: Current, db: DB) -> PhotoFile:
    return media_read(body, request, current, db, PhotoGrant)


class VideoRead(PhotoRead):
    kind: Literal["preview", "playback", "original"]
    part: int = Field(ge=0, lt=400)


@router.post("/videos/read", operation_id="readVideoFile")
def video_read(body: VideoRead, request: Request, current: Current, db: DB) -> PhotoFile:
    return media_read(body, request, current, db, VideoGrant)


def readable(db, row, people):
    if isinstance(row, VideoGrant):
        return True
    owner = db.get(Person, people[row.sender]).account_id
    source = getattr(row, "source_digest", None) or row.digest
    policy = protection(db, owner, source)
    if not policy:
        return not getattr(row, "approval_stamp", None)
    if not getattr(row, "approval_stamp", None):
        return False
    try:
        return row.approval_stamp == approval(
            db, policy, row.family, row.sender, row.recipient, source
        )
    except HTTPException as error:
        if error.detail != "photo_protected":
            raise
        return False


def media_read(body, request, current, db, grant):
    people = check(body, current, db, photo=grant is PhotoGrant)
    # The original may be fetched lazily in another statement. Keep the grant
    # stable until decryption finishes, including against a bulk record deletion.
    row = db.get(grant, body.asset, with_for_update={"read": True})
    if (
        not row
        or row.family != body.family
        or row.target != current[0].scope_id
        or row.recipient != body.member
        or row.sender not in people
        or row.access == "revoked"
        or (body.kind != "preview" and row.access != body.kind)
    ):
        raise HTTPException(403, "unavailable")
    if not readable(db, row, people):
        raise HTTPException(403, "photo_protected")
    if row.version != body.version:
        raise HTTPException(409, "stale_photo")
    kind = body.kind
    if grant is VideoGrant and kind in ("original", "playback"):
        if body.part * BLOCK >= row.size:
            raise HTTPException(422, "invalid_part")
        kind = f"part-{body.part}"
        blob = db.scalar(
            select(func.substr(grant.original, 1 + body.part * (BLOCK + 28), BLOCK + 28)).where(
                grant.asset == body.asset
            )
        )
    else:
        blob = row.original if kind == "original" else row.preview
    raw = cipher(request).decrypt(blob[:12], blob[12:], aad(row, kind))
    return PhotoFile(
        data=base64.b64encode(raw).decode(), size=len(raw), digest=sha256(raw).hexdigest()
    )


class AlbumContact(Model):
    member: UUID
    name: str
    role: str
    child: str
    sent: int
    received: int
    revoked: int


def contacts(db, body, people, here):
    refs = {pid: ref for ref, pid in people.items()}
    links = db.execute(
        select(ElderLink, ElderInvitation.role)
        .join(ElderInvitation, ElderInvitation.invitation_id == ElderLink.invitation_id)
        .where(
            ElderLink.family_id == body.family,
            ElderInvitation.status == "accepted",
            ElderInvitation.family_id == body.family,
            ElderInvitation.child_id == ElderLink.child_id,
        )
        .order_by(ElderLink.child_id, ElderInvitation.role, ElderLink.elder_id)
    )
    valid = set(
        db.execute(
            select(Person.person_id, DeviceSession.scope_id)
            .join(DeviceSession, DeviceSession.account_id == Person.account_id)
            .where(
                Person.person_id.in_(refs),
                DeviceSession.trusted,
                DeviceSession.expires_at > func.clock_timestamp(),
            )
        )
    )
    totals = {ref: [0, 0, 0] for ref in people}
    for g in (PhotoGrant, VideoGrant):
        for sender, recipient, access, target, count in db.execute(
            select(g.sender, g.recipient, g.access, g.target, func.count())
            .where(
                g.family == body.family,
                (g.sender == body.member) | ((g.recipient == body.member) & (g.target == here)),
            )
            .group_by(g.sender, g.recipient, g.access, g.target)
        ):
            outgoing = sender == body.member
            ref = recipient if outgoing else sender
            if ref not in totals:
                continue
            if access == "revoked":
                totals[ref][2] += count
            elif not outgoing:
                totals[ref][1] += count
            elif (people[ref], target) in valid:
                totals[ref][0] += count
    for link, role in links:
        ref = refs.get(link.elder_id)
        if not ref or ref == body.member:
            continue
        sent, received, revoked = totals[ref]
        yield AlbumContact(
            member=ref,
            name=db.get(Person, link.elder_id).nickname,
            role=role,
            child=db.get(Person, link.child_id).nickname,
            sent=sent,
            received=received,
            revoked=revoked,
        )


class CoupleBoard(PhotoBoard):
    contacts: list[AlbumContact]
    ended: bool
    relation: str


class CoupleChange(PhotoChange):
    relation: UUID


def couple_scope(body, current, db):
    people = check(body, current, db)
    me = people[body.member]
    pair = db.scalar(
        select(Partnership).where(
            Partnership.family_id == body.family,
            Partnership.ended_at.is_(None),
            (Partnership.first_id == me) | (Partnership.second_id == me),
        )
    )
    directions = {}
    if pair:
        refs = {v: k for k, v in people.items()}
        a, b = refs.get(pair.first_id), refs.get(pair.second_id)
        if a and b:
            if not pair.first_stopped:
                directions[a] = b
            if not pair.second_stopped:
                directions[b] = a
    return people, pair, directions


@router.post("/couple/list", operation_id="coupleBoard")
def couple_board(body: PhotoScope, current: Current, db: DB) -> CoupleBoard:
    people, pair, directions = couple_scope(body, current, db)
    peer = directions.get(body.member)
    devices = list(targets(db, {peer: people[peer]})) if peer else []
    items = []
    if pair:
        rows = db.scalars(
            select(CoupleGrant).where(
                CoupleGrant.family == body.family,
                CoupleGrant.relation == pair.invitation_id,
                CoupleGrant.access == "preview",
                (CoupleGrant.sender == body.member)
                | (
                    (CoupleGrant.recipient == body.member)
                    & (CoupleGrant.target == current[0].scope_id)
                ),
            )
        )
        items = [
            info(r)
            for r in rows
            if directions.get(r.sender) == r.recipient
            and (r.sender == body.member or readable(db, r, people))
        ]
    ended = bool(former_peers(db, body.family, people[body.member]))
    return CoupleBoard(
        ended=ended,
        contacts=list(contacts(db, body, people, current[0].scope_id)) if pair or ended else [],
        here=current[0].scope_id,
        devices=devices,
        items=items,
        relation=str(pair.invitation_id) if pair else "",
    )


@router.post("/couple/change", operation_id="changeCouple")
def couple_change(body: CoupleChange, request: Request, current: Current, db: DB) -> PhotoInfo:
    lock_self(db, current)
    _, pair, directions = couple_scope(body, current, db)
    retry = db.get(CoupleRetry, body.asset)
    if retry:
        if body.version or body.access != "preview":
            raise HTTPException(409, "stale_photo")
        body = body.model_copy(update={"asset": retry.asset})
    row = db.get(CoupleGrant, body.asset)
    if (
        not pair
        or pair.invitation_id != body.relation
        or directions.get(body.member) != body.recipient
        or body.access == "original"
        or (row and row.relation != body.relation)
    ):
        raise HTTPException(403, "unavailable")
    return media_change(body, request, current, db, CoupleGrant)


@router.post("/couple/read", operation_id="readCouple")
def couple_read(body: PhotoRead, request: Request, current: Current, db: DB) -> PhotoFile:
    _, pair, directions = couple_scope(body, current, db)
    row = db.get(CoupleGrant, body.asset)
    if (
        not pair
        or not row
        or row.relation != pair.invitation_id
        or directions.get(row.sender) != body.member
        or body.kind != "preview"
    ):
        raise HTTPException(403, "unavailable")
    return media_read(body, request, current, db, CoupleGrant)


# One board for the account diary. The independent upload and couple endpoints
# remain available to older clients, with their original permission checks.
MediaKind = Literal["photo", "video", "couple"]
MEDIA_GRANTS = {"photo": PhotoGrant, "video": VideoGrant, "couple": CoupleGrant}


def active_access(grant):
    if grant is VideoGrant:
        return ("preview", "playback", "original")
    return ("preview", "original")


class MediaItem(PhotoInfo):
    kind: MediaKind
    name: str
    record: str
    time: str


class MediaBoard(Model):
    here: UUID
    devices: list[PhotoTarget]
    items: list[MediaItem]


class MediaScope(PhotoScope):
    recall: bool = False
    photo_targets: bool = False


def photo_destinations(db, body, people):
    me = people[body.member]
    blocked = set()
    for pair in db.scalars(
        select(Partnership).where((Partnership.first_id == me) | (Partnership.second_id == me))
    ):
        if pair.ended_at or pair.first_stopped or pair.second_stopped:
            blocked.update((pair.first_id, pair.second_id))
    return {ref: pid for ref, pid in people.items() if pid != me and pid not in blocked}


@router.post("/media", operation_id="mediaBoard")
def media_board_for_diary(body: MediaScope, current: Current, db: DB) -> MediaBoard:
    photos = check(body, current, db, photo=True)
    general, pair, directions = {}, None, {}
    if adult(db, db.get(Membership, (body.family, current[2].person_id))):
        general, pair, directions = couple_scope(body, current, db)
    here = current[0].scope_id
    if body.recall:
        photos = photo_destinations(db, body, photos) | {body.member: photos[body.member]}
        available = {}
    elif body.photo_targets:
        available = photo_destinations(db, body, photos)
    else:
        pairs = roster(db, current)
        available = {
            ref: pid
            for ref, pid in general.items()
            if ref in pairs and pairs[ref][0] == body.member
        }
    items = []
    for kind, grant in MEDIA_GRANTS.items():
        if body.recall and grant is not PhotoGrant:
            continue
        people = photos if grant is PhotoGrant else general
        if body.member not in people:
            continue
        rows = db.scalars(
            select(grant)
            .options(defer(grant.preview))
            .where(
                grant.family == body.family,
                grant.access.in_(active_access(grant)),
                (grant.sender == body.member)
                | ((grant.recipient == body.member) & (grant.target == here)),
            )
            .order_by(grant.shared_at.desc(), grant.asset)
        )
        for row in rows:
            sent = row.sender == body.member
            peer = row.recipient if sent else row.sender
            if peer not in people:
                continue
            if grant is CoupleGrant and (
                not pair
                or row.relation != pair.invitation_id
                or directions.get(row.sender) != row.recipient
            ):
                continue
            if not sent and not readable(db, row, people):
                continue
            # A receiving device never learns the ID of a private record.
            source = getattr(row, "record", None)
            if body.recall:
                if sent or not source or not row.record_time:
                    continue
                author = db.get(Person, people[row.sender])
                public_id = db.get(Account, author.account_id).public_id
                story = uuid5(NAMESPACE_URL, f"yangyang/personal/{public_id}/{source}")
                marker = db.get(ArchiveMark, (author.person_id, story))
                if marker and marker.archived:
                    continue
            items.append(
                MediaItem(
                    **info(row).model_dump(),
                    kind=kind,
                    name=db.get(Person, people[peer]).nickname,
                    record=str(source) if sent and source else "",
                    time=getattr(row, "record_time", None) or "",
                )
            )
    return MediaBoard(here=here, devices=list(targets(db, available)), items=items)


RecordAccess = Literal["preview", "playback", "original"]


class _RecordChange(PhotoChange):
    access: RecordAccess


class RecordMediaShare(PhotoScope):
    proof: str = Field(default="", max_length=64)
    asset: UUID
    recipient: UUID
    target: UUID
    record: UUID
    video: bool
    access: RecordAccess
    digest: str = Field(pattern="^[a-f0-9]{64}$")


def checked_attachment(db, account, body):
    row = db.get(PrivateRecord, (account.account_id, "diary", body.record))
    denied = HTTPException(409, "record_changed")
    if not row or not row.payload:
        raise denied
    data = loads(row.payload)
    family = str(body.family)
    recipients = data.get("recipients", [])
    if (
        data.get("author") != account.public_id
        or data.get("trashedAt") is not None
        or data.get("journalFamily") not in (None, family)
        or (
            data.get("memberKey") is not None
            and not str(data["memberKey"]).startswith(f"member:{family}:")
        )
        or (
            recipients is not None
            and (
                not isinstance(recipients, list)
                or any(not isinstance(p, dict) or p.get("family") != family for p in recipients)
            )
        )
    ):
        raise denied
    if body.video:
        if not row.video or row.video != body.digest:
            raise denied
        raw = b"".join(
            db.scalars(
                select(PrivateVideoBlock.data)
                .where(
                    PrivateVideoBlock.owner == account.account_id,
                    PrivateVideoBlock.record == row.record,
                    PrivateVideoBlock.video == row.video,
                )
                .order_by(PrivateVideoBlock.part)
            )
        )
    else:
        try:
            raw = base64.b64decode(data["photo"], validate=True)
        except (KeyError, TypeError, ValueError):
            raise denied from None
    if sha256(raw).hexdigest() != body.digest:
        raise denied
    stamp = data.get("occurredAt") or data.get("time")
    try:
        date = datetime.fromisoformat(stamp).isoformat()
    except (TypeError, ValueError):
        date = None
    if body.access == "preview":
        raw = video_preview(raw) if body.video else preview(raw)
    elif body.access == "playback":
        raw = playback_copy(raw)
    return raw, date


def protection(db, owner, digest):
    return db.scalar(
        select(PhotoProtection)
        .where(
            PhotoProtection.owner == owner,
            (PhotoProtection.digest == digest) | (PhotoProtection.thumbnail == digest),
        )
        .order_by((PhotoProtection.thumbnail == digest).desc())
        .with_for_update(read=True)
    )


class PhotoSubject(Model):
    key: str
    name: str
    eligible: bool
    allowed: bool


class PhotoPermissions(Model):
    revision: str
    subjects: list[PhotoSubject]


class PhotoDecision(Model):
    item: RecordMediaShare
    subject: str
    revision: str
    allow: bool


def permission_state(db, policy, family, sender, recipient, digest):
    people = {f"member:{family}:{m.member_ref}": m.person_id for m in members(db, family)}
    if policy.digest != digest or not policy.subjects or not set(policy.subjects) <= people.keys():
        raise HTTPException(403, "photo_protected")
    versions = {
        r.child_id: r.version
        for r in db.execute(
            verified_guardians()
            .where(
                # A family role or a record author alone cannot stand in for a child.
                GuardianVerification.account_id == policy.owner,
                GuardianVerification.child_id.in_(people.values()),
            )
            .with_for_update(read=True, of=GuardianVerification)
        )
    }
    grants = policy.approvals.get(f"{sender}:{recipient}", {})
    rows = []
    for k in policy.subjects:
        person = db.get(Person, people[k])
        version = versions.get(person.person_id)
        active = version is not None and person.account_id is None
        rows.append(
            PhotoSubject(
                key=k,
                name=person.nickname,
                eligible=active,
                allowed=active and grants.get(k, {}).get("version") == version,
            )
        )
    revision = sha256(
        repr(
            (
                digest,
                sender,
                recipient,
                [(r.key, versions.get(people[r.key]), grants.get(r.key)) for r in rows],
            )
        ).encode()
    ).hexdigest()
    return PhotoPermissions(revision=revision, subjects=rows), versions, people


def approval(db, policy, family, sender, recipient, digest):
    state, _, _ = permission_state(db, policy, family, sender, recipient, digest)
    if not all(r.allowed for r in state.subjects):
        raise HTTPException(403, "photo_protected")
    return state.revision


class PhotoReview(Model):
    proof: str
    image: str
    count: int


def checked_destination(body, current, db):
    account, _ = lock_self(db, current)
    people = check(body, current, db, photo=not body.video)
    if body.video:
        pairs = roster(db, current)
        allowed = body.recipient in pairs and pairs[body.recipient][0] == body.member
    else:
        allowed = body.recipient in photo_destinations(db, body, people)
    if (
        body.recipient not in people
        or not allowed
        or not any(
            t.target == body.target for t in targets(db, {body.recipient: people[body.recipient]})
        )
    ):
        raise HTTPException(403, "unavailable")
    return account


@router.post("/permissions", operation_id="photoPermissions")
def photo_permissions(body: RecordMediaShare, current: Current, db: DB) -> PhotoPermissions:
    return decide_photo(body, current, db, None)


@router.post("/decision", operation_id="decidePhoto")
def photo_decision(body: PhotoDecision, current: Current, db: DB) -> PhotoPermissions:
    return decide_photo(body.item, current, db, body)


def decide_photo(body, current, db, decision):
    if body.video or body.access != "preview":
        raise HTTPException(422, "invalid_access")
    account = checked_destination(body, current, db)
    checked_attachment(db, account, body)
    policy = protection(db, account.account_id, body.digest)
    if not policy and not decision:
        return PhotoPermissions(revision="", subjects=[])
    if not policy:
        raise HTTPException(403, "photo_protected")
    args = (db, policy, body.family, body.member, body.recipient, body.digest)
    state, versions, people = permission_state(*args)
    if not decision:
        return state
    key = decision.subject
    if state.revision != decision.revision:
        raise HTTPException(409, "record_changed")
    if not any(r.key == key and (r.eligible or not decision.allow) for r in state.subjects):
        raise HTTPException(403, "photo_protected")
    scope = f"{body.member}:{body.recipient}"
    grants = dict(policy.approvals.get(scope, {}))
    grants[key] = {
        "version": versions.get(people[key]) if decision.allow else None,
        "nonce": str(uuid4()),
    }
    policy.approvals = {**policy.approvals, scope: grants}
    result = permission_state(*args)[0]
    db.commit()
    return result


def review_photo(body, request, current, db, account, raw):
    policy = protection(db, account.account_id, body.digest)
    if not policy:
        return PhotoReview(proof="", image="", count=0), None
    stamp = approval(db, policy, body.family, body.member, body.recipient, body.digest)
    if body.access != "preview":
        raise HTTPException(403, "photo_protected")
    version = db.get(PrivateRecord, (account.account_id, "diary", body.record)).version
    material = (body.model_dump_json(exclude={"proof"}), str(current[0].scope_id), version, stamp)
    proof = hmac.digest(request.app.state.key, repr(material).encode(), "sha256").hex()
    return PhotoReview(
        proof=proof, image=base64.b64encode(raw).decode(), count=len(policy.subjects)
    ), stamp


@router.post("/review-record", operation_id="reviewRecordPhoto")
def review_record(
    body: RecordMediaShare, request: Request, current: Current, db: DB
) -> PhotoReview:
    if body.video:
        raise HTTPException(422, "invalid_access")
    account = checked_destination(body, current, db)
    raw, _ = checked_attachment(db, account, body)
    return review_photo(body, request, current, db, account, raw)[0]


@router.post("/share-record", operation_id="shareRecordMedia")
def share_record_media(
    body: RecordMediaShare, request: Request, current: Current, db: DB
) -> PhotoInfo:
    if body.access == "playback" and not body.video:
        raise HTTPException(422, "invalid_access")
    # Serialize issuance with record deletion. Compare the selected attachment
    # before using its bytes, never identify a story by the hash of a file.
    account = checked_destination(body, current, db)
    grant = VideoGrant if body.video else PhotoGrant
    duplicate = db.scalar(
        select(grant.asset).where(
            grant.sender == body.member,
            grant.record == body.record,
            grant.target == body.target,
            grant.access != "revoked",
        )
    )
    if duplicate and duplicate != body.asset:
        raise HTTPException(409, "already_shared")
    raw, time = checked_attachment(db, account, body)
    stamp = None
    if not body.video:
        result, stamp = review_photo(body, request, current, db, account, raw)
        if (body.proof or "") != result.proof:
            raise HTTPException(403, "photo_protected")
        if stamp:
            time = None
    change = _RecordChange(
        family=body.family,
        member=body.member,
        asset=body.asset,
        recipient=body.recipient,
        target=body.target,
        version=0,
        access=body.access,
        data="",
        digest=sha256(raw).hexdigest(),
    )
    return media_change(
        change,
        request,
        current,
        db,
        grant,
        raw,
        record=body.record,
        record_time=time,
        source_digest=None if body.video else body.digest,
        approval_stamp=stamp,
    )


class SentMedia(PhotoScope):
    asset: UUID
    version: int
    kind: MediaKind


def sent_grant(body, current, db):
    people = check(body, current, db, photo=body.kind == "photo")
    grant = MEDIA_GRANTS[body.kind]
    row = db.get(grant, body.asset, with_for_update=True)
    if not row or row.family != body.family or row.sender != body.member:
        raise HTTPException(403, "unavailable")
    if row.version != body.version or row.access == "revoked":
        raise HTTPException(409, "stale_photo")
    return row, people


@router.post("/sent-preview", operation_id="readSentPreview")
def sent_preview(body: SentMedia, request: Request, current: Current, db: DB) -> PhotoFile:
    row, people = sent_grant(body, current, db)
    if row.recipient not in people:
        raise HTTPException(403, "unavailable")
    if body.kind == "couple":
        _, pair, directions = couple_scope(body, current, db)
        if (
            not pair
            or pair.invitation_id != row.relation
            or directions.get(row.sender) != row.recipient
        ):
            raise HTTPException(403, "unavailable")
    raw = cipher(request).decrypt(row.preview[:12], row.preview[12:], aad(row, "preview"))
    return PhotoFile(
        data=base64.b64encode(raw).decode(), size=len(raw), digest=sha256(raw).hexdigest()
    )


@router.post("/stop", operation_id="stopMedia", status_code=204)
def stop_media(body: SentMedia, current: Current, db: DB):
    account, _ = lock_self(db, current)
    row, _ = sent_grant(body, current, db)
    if isinstance(row, PhotoGrant) and row.approval_stamp:
        policy = db.get(
            PhotoProtection, (account.account_id, row.source_digest), with_for_update=True
        )
        if policy:
            policy.approvals = {
                k: v for k, v in policy.approvals.items() if k != f"{row.sender}:{row.recipient}"
            }
    row.access = "revoked"
    row.version += 1
    row.preview = row.original = b""
    db.commit()


class MovieFrame(PhotoScope):
    record: UUID
    digest: str = Field(pattern="^[a-f0-9]{64}$")
    revision: str = Field(default="", max_length=64)
    subject: str = Field(default="", max_length=100)
    allow: bool = False

    @property
    def video(self):
        return False

    @property
    def access(self):
        return "original"


@router.post("/edit", operation_id="editPhoto")
def edit_photo(body: MovieFrame, current: Current, db: DB) -> PhotoPermissions:
    return creation_permissions(body, current, db, editing=True)


@router.post("/movie", operation_id="movieFrame")
def movie_frame(body: MovieFrame, current: Current, db: DB) -> PhotoPermissions:
    return creation_permissions(body, current, db, editing=False)


class CardFrame(MovieFrame):
    @property
    def video(self):
        return self.mode in ("maskVideo", "clipVideo")

    mode: str = Field(pattern="^(yearbook|compose|carousel|export|mask|maskVideo|clip|clipVideo)$")
    recipient: str = Field(default="", pattern="^([a-f0-9]{64})?$")


class MaskJob(CardFrame):
    boxes: list[MaskBox] = Field(max_length=16)


@router.post("/redact", operation_id="redactMedia")
def redact_media(body: MaskJob, current: Current, db: DB) -> MaskResult:
    if (
        body.mode not in ("mask", "maskVideo")
        or not body.revision
        or body.subject
        or not body.allow
    ):
        raise HTTPException(422, "invalid_input")
    card_frame(body, current, db)
    raw, _ = checked_attachment(db, lock_self(db, current)[0], body)
    db.rollback()
    try:
        result = render(raw, body.video, body.boxes)
    except (
        ValueError,
        OSError,
        IndexError,
        SyntaxError,
        OverflowError,
        av.FFmpegError,
        Image.DecompressionBombError,
    ):
        raise HTTPException(422, "unsupported_media") from None
    card_frame(body, current, db)
    return result


@router.post("/card", operation_id="cardFrame")
def card_frame(body: CardFrame, current: Current, db: DB) -> PhotoPermissions:
    if (body.mode in ("export", "mask", "maskVideo", "clip", "clipVideo")) != bool(body.recipient):
        raise HTTPException(422, "recipient_required")
    return creation_permissions(body, current, db, editing=True)


def creation_permissions(
    body: MovieFrame, current: Current, db: DB, *, editing: bool
) -> PhotoPermissions:
    account, _ = lock_self(db, current)
    check(body, current, db)
    checked_attachment(db, account, body)
    if body.video:
        # Old rows may predate protection. Include untouched copies (even in
        # trash) before computing the stamp or recording any new decision.
        from yangyang.identity.records import protect_photo

        for payload in db.scalars(
            select(PrivateRecord.payload).where(
                PrivateRecord.owner == account.account_id,
                PrivateRecord.kind == "diary",
                PrivateRecord.video == body.digest,
            )
        ):
            sibling = loads(payload)
            if any(
                k in sibling
                for k in ("permissions", "exportAllowed", "revoked", "expiresAt", "preview")
            ) or sibling.get("viewOnly"):
                raise HTTPException(403, "photo_protected")
            protect_photo(db, account.account_id, sibling, video=body.digest)
    policy = protection(db, account.account_id, body.digest)
    row = db.get(PrivateRecord, (account.account_id, "diary", body.record))
    data = loads(row.payload)
    tags = set(data.get("journalPeople") or {})
    if isinstance(body, CardFrame) and body.mode in ("mask", "clip", "yearbook"):
        tags.update(
            db.scalars(
                select(MaskSubject.subject).where(
                    MaskSubject.owner == account.account_id, MaskSubject.digest == body.digest
                )
            )
        )
    if data.get("memberKey") is not None:
        tags.add(data["memberKey"])
    if (
        any(k in data for k in ("permissions", "exportAllowed", "revoked", "expiresAt"))
        or data.get("viewOnly")
        or (
            not body.video
            and data.get("photoHash") not in (None, sha256(data["photo"].encode()).hexdigest())
        )
    ):
        raise HTTPException(403, "photo_protected")
    # A received preview cannot become an original by changing the family or
    # copying its bytes into a new diary entry. Only inspect this person's grants.
    from .models import Membership

    own_memberships = select(Membership.member_ref).where(
        Membership.person_id == current[2].person_id
    )
    for grant in (PhotoGrant, CoupleGrant, VideoGrant):
        if db.scalar(
            select(grant.asset)
            .where(grant.recipient.in_(own_memberships), grant.digest == body.digest)
            .limit(1)
        ):
            raise HTTPException(403, "photo_protected")
    if editing and "preview" in data:
        raise HTTPException(403, "photo_protected")
    action = "edit"
    if isinstance(body, CardFrame):
        action = f"card:{body.mode}:{body.recipient}"
    if not policy:
        if tags or body.subject:
            raise HTTPException(403, "photo_protected")
        stamp = sha256(
            f"{body.family}:{body.member}:{body.record}:{row.version}:{body.digest}".encode()
        ).hexdigest()
        if editing:
            stamp = sha256(f"{action}:{stamp}".encode()).hexdigest()
        if body.revision and body.revision != stamp:
            raise HTTPException(409, "record_changed")
        if body.revision and not body.allow:
            raise HTTPException(403, "photo_protected")
        return PhotoPermissions(revision=stamp, subjects=[])
    # Refuse additional people without a verified decision path.
    if not tags <= set(policy.subjects) | {f"member:{body.family}:{body.member}"}:
        raise HTTPException(403, "photo_protected")
    purpose = f"{action}:{body.record}:{row.version}" if editing else f"movie:{body.record}"
    args = (db, policy, body.family, body.member, purpose, body.digest)
    state, versions, people = permission_state(*args)
    if (body.subject or body.revision) and body.revision != state.revision:
        raise HTTPException(409, "record_changed")
    if not body.subject:
        if body.revision and not all(r.allowed for r in state.subjects):
            raise HTTPException(403, "photo_protected")
        return state
    key = body.subject
    if not any(r.key == key and (r.eligible or not body.allow) for r in state.subjects):
        raise HTTPException(403, "photo_protected")
    scope = f"{body.member}:{purpose}"
    grants = dict(policy.approvals.get(scope, {}))
    grants[key] = {
        "version": versions.get(people[key]) if body.allow else None,
        "nonce": str(uuid4()),
    }
    policy.approvals = {**policy.approvals, scope: grants}
    result = permission_state(*args)[0]
    db.commit()
    return result


class ClipPart(Model):
    source: CardFrame
    start: int = Field(ge=0, lt=150)
    end: int = Field(ge=0, le=150)
    speed: int = Field(ge=1, le=2)
    freeze: bool


class ClipJob(Model):
    parts: list[ClipPart] = Field(min_length=1, max_length=5)
    fade: bool
    denoise: bool
    voice: str = Field(max_length=1000000)
    caption: str = Field(max_length=140000)
    gif: bool


@router.post("/clips", operation_id="makeClip")
def make_clip(body: ClipJob, current: Current, db: DB) -> MaskResult:
    import wave

    from .clips import compose

    first = body.parts[0].source

    def validate():
        for part in body.parts:
            src = part.source
            if (
                src.mode not in ("clip", "clipVideo")
                or not src.revision
                or src.subject
                or not src.allow
                or (src.family, src.member, src.recipient)
                != (first.family, first.member, first.recipient)
            ):
                raise HTTPException(422, "invalid_input")
            card_frame(src, current, db)

    validate()
    account = lock_self(db, current)[0]
    raws = [checked_attachment(db, account, p.source)[0] for p in body.parts]
    db.rollback()
    try:
        result = compose(
            body,
            raws,
            base64.b64decode(body.caption, validate=True),
            base64.b64decode(body.voice, validate=True),
        )
    except (
        ValueError,
        OSError,
        IndexError,
        SyntaxError,
        OverflowError,
        av.FFmpegError,
        Image.DecompressionBombError,
        wave.Error,
        EOFError,
    ):
        raise HTTPException(422, "unsupported_media") from None
    validate()
    return result
