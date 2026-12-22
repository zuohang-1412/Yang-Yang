import base64
import hmac
import io
import os
from hashlib import sha256
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import APIRouter, HTTPException, Request
from PIL import Image, ImageOps
from pydantic import Field
from sqlalchemy import func, select

from yangyang.identity.api import DB, Current
from yangyang.identity.models import DeviceSession, Person
from yangyang.identity.schema import Model, Problem

from .admin import adult, members
from .models import Family, PhotoGrant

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


def check(body, current, db):
    if not current[0].trusted:
        raise HTTPException(403, "trusted_device_required")
    db.get(Family, body.family, with_for_update=True)
    people = {m.member_ref: m.person_id for m in members(db, body.family) if adult(db, m)}
    if people.get(body.member) != current[2].person_id:
        raise HTTPException(403, "membership_required")
    return people


def info(row):
    return PhotoInfo.model_validate(row, from_attributes=True)


@router.post("/list", operation_id="photoBoard")
def board(body: PhotoScope, current: Current, db: DB) -> PhotoBoard:
    people = check(body, current, db)
    rows = db.scalars(
        select(PhotoGrant).where(
            PhotoGrant.family == body.family,
            (PhotoGrant.sender == body.member) | (PhotoGrant.recipient == body.member),
            PhotoGrant.access != "revoked",
        )
    )
    return PhotoBoard(
        here=current[0].scope_id,
        devices=list(targets(db, people)),
        items=[
            info(r)
            for r in rows
            if r.sender in people
            and r.recipient in people
            and (r.sender == body.member or r.target == current[0].scope_id)
        ],
    )


def preview(raw):
    try:
        with Image.open(io.BytesIO(raw), formats=["JPEG", "PNG", "WEBP"]) as image:
            if image.width * image.height > 20000000 or getattr(image, "is_animated", False):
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
    return f"{row.family}/{row.sender}/{row.recipient}/{row.asset}/{kind}/{row.digest}".encode()


@router.post("/change", operation_id="changePhoto")
def change(body: PhotoChange, request: Request, current: Current, db: DB) -> PhotoInfo:
    people = check(body, current, db)
    row = db.get(PhotoGrant, body.asset)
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
            or body.access == "original"
        ):
            raise HTTPException(409, "stale_photo")
        row.version += 1
        row.access = body.access
        row.original = b""
        if body.access == "revoked":
            row.preview = b""
    else:
        if not any(
            t.member == body.recipient and t.target == body.target for t in targets(db, people)
        ):
            raise HTTPException(403, "unavailable")
        if body.version or body.access == "revoked":
            raise HTTPException(409, "stale_photo")
        try:
            raw = base64.b64decode(body.data, validate=True)
        except ValueError:
            raise HTTPException(422, "invalid_photo") from None
        if len(raw) > 4194304 or sha256(raw).hexdigest() != body.digest:
            raise HTTPException(422, "invalid_photo")
        row = PhotoGrant(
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

        def seal(kind, data):
            nonce = os.urandom(12)
            return nonce + cipher(request).encrypt(nonce, data, aad(row, kind))

        row.preview = seal("preview", preview(raw))
        if body.access == "original":
            row.original = seal("original", raw)
        db.add(row)
    result = info(row)
    db.commit()
    return result


@router.post("/read", operation_id="readPhotoFile")
def read(body: PhotoRead, request: Request, current: Current, db: DB) -> PhotoFile:
    people = check(body, current, db)
    row = db.get(PhotoGrant, body.asset)
    if (
        not row
        or row.family != body.family
        or row.target != current[0].scope_id
        or row.recipient != body.member
        or row.sender not in people
        or row.access == "revoked"
        or (body.kind == "original" and row.access != "original")
    ):
        raise HTTPException(403, "unavailable")
    if row.version != body.version:
        raise HTTPException(409, "stale_photo")
    blob = row.original if body.kind == "original" else row.preview
    raw = cipher(request).decrypt(blob[:12], blob[12:], aad(row, body.kind))
    return PhotoFile(
        data=base64.b64encode(raw).decode(), size=len(raw), digest=sha256(raw).hexdigest()
    )
