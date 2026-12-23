import base64
import hashlib
import hmac
import json
import os
import re
import time
from datetime import UTC, datetime
from pathlib import Path
from uuid import UUID, uuid4

from cryptography.exceptions import InvalidSignature, InvalidTag
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request
from pydantic import Field
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, DeviceSession
from yangyang.identity.schema import Model

from .api import router
from .life import life_board
from .models import Family


class Archive(Base):
    __tablename__ = "backup_archive"
    id: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[str]
    scope: Mapped[str]
    session: Mapped[UUID]
    digest: Mapped[str]
    total: Mapped[int]
    created: Mapped[int]
    ready: Mapped[bool]


class Block(Base):
    __tablename__ = "backup_block"
    archive: Mapped[UUID] = mapped_column(primary_key=True)
    part: Mapped[int] = mapped_column(primary_key=True)
    payload: Mapped[bytes]


class Event(Base):
    __tablename__ = "backup_event"
    id: Mapped[UUID] = mapped_column(primary_key=True)
    archive: Mapped[UUID]
    session: Mapped[UUID]
    action: Mapped[str]
    at: Mapped[int]


BLOCK_BYTES = 256 * 1024
PERSONAL_BLOCKS = 320
FAMILY_BLOCKS = 8


class CopyRequest(Model):
    archive: UUID
    owner: str
    scope: str = Field(max_length=48)
    action: str = Field(pattern="^(put|commit|get|cancel|status)$")
    part: int = Field(ge=0, lt=PERSONAL_BLOCKS)
    total: int = Field(ge=1, le=PERSONAL_BLOCKS)
    digest: str = Field(pattern="^[0-9a-f]{64}$")
    data: str = Field(max_length=350000)


class CopyReceipt(Model):
    data: str
    created: int
    ready: bool


def check_family(raw, board, row):
    latest = {}
    for item in board.items:
        if str(item.family) != row.scope or item.incoming:
            continue
        key = str(item.record)
        if key not in latest or latest[key]["version"] < item.version:
            latest[key] = {"id": key, "version": item.version, "body": item.content}
        elif latest[key]["version"] == item.version and latest[key]["body"] != item.content:
            raise HTTPException(409)
    try:
        doc = json.loads(raw)
        items = doc["items"]
        if (
            not isinstance(items, list)
            or not items
            or doc != {"owner": row.owner, "scope": row.scope, "items": items}
        ):
            raise HTTPException(409)
        seen = set()
        for item in items:
            key = item["id"]
            if key in seen or latest.get(key) != item:
                raise HTTPException(409)
            seen.add(key)
        if not row.ready and seen != latest.keys():
            raise HTTPException(409)
    except (ValueError, KeyError, TypeError, RecursionError):
        raise HTTPException(409) from None


def storage(db, row, master):
    key = hmac.digest(master, b"backup-v1:" + row.id.bytes + row.scope.encode(), "sha256")
    cipher = AESGCM(key)

    def read(i):
        block = db.get(Block, (row.id, i))
        if not block:
            raise HTTPException(409)
        raw = block.payload
        try:
            return cipher.decrypt(raw[:12], raw[12:], str(i).encode())
        except (InvalidTag, ValueError):
            raise HTTPException(409, "corrupt_block") from None

    return cipher, read


def witnessed(db, row, board, master):
    # Operator-owned enrollment is separate from the reader's signed receipt.
    # No API writes either file. No enrollment is shipped with the app.
    directory = os.getenv("YY_ARCHIVE_WITNESSES")
    if not directory:
        return 0
    try:
        root = Path(directory)
        policy = json.loads((root / f"{row.id}.placement").read_text())
        if (
            not all(
                isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v)
                for v in (policy["source"], policy["target"])
            )
            or policy["source"].casefold() == policy["target"].casefold()
            or policy["sourceSession"] != str(row.session)
        ):
            return 0
        proof = json.loads((root / f"{row.id}.receipt").read_text())
        signature = bytes.fromhex(proof.pop("signature"))
        verifier = Ed25519PublicKey.from_public_bytes(bytes.fromhex(policy["publicKey"]))
        verifier.verify(signature, json.dumps(proof, sort_keys=True).encode())
        reader = UUID(proof["reader"])
        stamp = proof["at"]
        if (
            type(proof.get("manifestVersion")) is not int
            or proof["manifestVersion"] != 1
            or reader == row.session
            or policy["reader"] != str(reader)
            or proof["archive"] != str(row.id)
            or proof["digest"] != row.digest
            or type(stamp) is not int
            or not row.created <= stamp <= time.time() + 60
        ):
            return 0
        if not db.scalar(
            select(Event.id)
            .join(DeviceSession, DeviceSession.scope_id == Event.session)
            .join(Account, Account.account_id == DeviceSession.account_id)
            .where(
                Account.public_id == row.owner,
                DeviceSession.trusted,
                DeviceSession.expires_at > func.clock_timestamp(),
                Event.archive == row.id,
                Event.session == reader,
                Event.action == "get",
                Event.at <= stamp + 60,
            )
        ):
            return 0
        _, read = storage(db, row, master)
        digest = hashlib.sha256()
        family = bytearray()
        for i in range(row.total):
            block = read(i)
            digest.update(block)
            if row.scope != "个人":
                family.extend(block)
        if family:
            check_family(family, board, row)
        return stamp if digest.hexdigest() == row.digest else 0
    except (
        OSError,
        ValueError,
        KeyError,
        TypeError,
        AttributeError,
        InvalidSignature,
        HTTPException,
    ):
        return 0


@router.post("/backups", operation_id="backupBlock")
def backup_block(body: CopyRequest, request: Request, current: Current, db: DB) -> CopyReceipt:
    device, account, _ = current
    if not device.trusted or body.owner != account.public_id or body.part >= body.total:
        raise HTTPException(403)
    now = int(datetime.now(UTC).timestamp())
    # Serialize first writes too, before there is a row to lock.
    db.execute(select(func.pg_advisory_xact_lock(body.archive.int >> 65)))
    row = db.get(Archive, body.archive, with_for_update=True)
    if row and (row.owner, row.scope, row.digest, row.total) != (
        body.owner,
        body.scope,
        body.digest,
        body.total,
    ):
        raise HTTPException(403)
    if row and not row.ready and row.session != device.scope_id:
        raise HTTPException(403)

    def erase(obj):
        db.execute(delete(Block).where(Block.archive == obj.id))
        db.delete(obj)

    def finish(data="", ready=False):
        db.add(
            Event(
                id=uuid4(),
                archive=body.archive,
                session=device.scope_id,
                action=body.action,
                at=now,
            )
        )
        stamp = row.created if row else now
        db.commit()
        return CopyReceipt(data=data, created=stamp, ready=ready)

    if body.action == "cancel":
        if row and not row.ready and row.session == device.scope_id:
            erase(row)
        return finish(ready=bool(row and row.ready))
    for old in db.scalars(
        select(Archive)
        .where(Archive.owner == body.owner, Archive.ready.is_(False), Archive.created < now - 3600)
        .with_for_update(skip_locked=True)
    ):
        if old is not row:
            erase(old)
    personal = body.scope == "个人"
    if not personal:
        try:
            family = UUID(body.scope)
        except ValueError:
            raise HTTPException(403) from None
        # Serialize reads with stop_life, which removes all copies for this author.
        db.get(Account, account.account_id, with_for_update=True)
        db.get(Family, family, with_for_update=True)
        if body.total > FAMILY_BLOCKS:
            raise HTTPException(413, "backup_capacity")
        board = life_board(current, db)
        if not any(s.enabled and s.family == family for s in board.scopes):
            raise HTTPException(403)
    if body.action == "status":
        stored = set(db.scalars(select(Block.part).where(Block.archive == body.archive)))
        if row and not row.ready:
            row.created = now
        return finish(
            "".join("1" if i in stored else "0" for i in range(body.total)), bool(row and row.ready)
        )
    if not row:
        if body.action != "put" or body.part != 0:
            raise HTTPException(409)
        row = Archive(
            id=body.archive,
            owner=body.owner,
            scope=body.scope,
            session=device.scope_id,
            digest=body.digest,
            total=body.total,
            created=now,
            ready=False,
        )
        db.add(row)
    cipher, read = storage(db, row, request.app.state.key)

    if body.action == "put":
        try:
            raw = base64.b64decode(body.data, validate=True)
        except ValueError:
            raise HTTPException(422) from None
        if len(raw) > BLOCK_BYTES:
            raise HTTPException(413, "backup_capacity")
        if not raw or row.ready:
            raise HTTPException(409)
        if db.get(Block, (row.id, body.part)):
            if read(body.part) != raw:
                raise HTTPException(409)
            return CopyReceipt(data="", created=row.created, ready=False)
        row.created = now
        nonce = os.urandom(12)
        db.merge(
            Block(
                archive=row.id,
                part=body.part,
                payload=nonce + cipher.encrypt(nonce, raw, str(body.part).encode()),
            )
        )
        return finish()
    if body.action == "get" and not row.ready:
        raise HTTPException(409)
    if body.action == "commit" or not personal:
        digest = hashlib.sha256()
        content = bytearray()
        for i in range(row.total):
            chunk = read(i)
            digest.update(chunk)
            if personal:
                if len(chunk) <= 28:
                    raise HTTPException(409)
            else:
                content.extend(chunk)
        if digest.hexdigest() != row.digest:
            raise HTTPException(409)
        if not personal:
            check_family(content, board, row)
        if not row.ready:
            row.created = now
            row.ready = True
        elif body.action == "commit":
            return CopyReceipt(data="", created=row.created, ready=True)
    if body.action == "get":
        return finish(base64.b64encode(read(body.part)).decode(), True)
    return finish(ready=True)


class BackupInfo(Model):
    verified_at: int = 0
    archive: UUID
    scope: str
    digest: str
    total: int
    created: int


class BackupIndex(Model):
    entries: list[BackupInfo]


@router.get("/backups", operation_id="backupIndex")
def backup_index(request: Request, current: Current, db: DB) -> BackupIndex:
    board = life_board(current, db)
    allowed = {"个人", *(str(s.family) for s in board.scopes if s.enabled)}
    rows = db.scalars(
        select(Archive)
        .where(
            Archive.owner == current[1].public_id,
            Archive.ready.is_(True),
            Archive.scope.in_(allowed),
        )
        .order_by(Archive.created.desc())
    )
    return BackupIndex(
        entries=[
            BackupInfo(
                verified_at=witnessed(db, r, board, request.app.state.key),
                archive=r.id,
                scope=r.scope,
                digest=r.digest,
                total=r.total,
                created=r.created,
            )
            for r in rows
        ]
    )


class RestoreTicket(Base):
    __tablename__ = "restore_ticket"
    code: Mapped[str] = mapped_column(primary_key=True)
    archive: Mapped[UUID]
    target: Mapped[UUID]
    fingerprint: Mapped[str]
    expires: Mapped[int]
    approved: Mapped[bool]


class RestoreHolder(Base):
    __tablename__ = "restore_holder"
    owner: Mapped[str] = mapped_column(primary_key=True)
    opaque: Mapped[str] = mapped_column(primary_key=True)
    holder: Mapped[UUID]


class RestoreCheck(Model):
    archive: UUID
    action: str = Field(pattern="^(local|request|approve|poll|consume|cancel)$")
    code: str = Field(pattern="^([a-f0-9]{16})?$")
    keys: str = Field(min_length=64, max_length=650000, pattern="^[a-f0-9]{64}(,[a-f0-9]{64})*$")


class RestoreState(Model):
    code: str
    ready: bool


@router.post("/backups/restore", operation_id="restoreCheck")
def restore_check(body: RestoreCheck, current: Current, db: DB) -> RestoreState:
    from yangyang.identity.models import DeviceSession

    device, account, _ = current
    if not device.trusted:
        raise HTTPException(403)
    db.get(Account, account.account_id, with_for_update=True)
    row = db.get(Archive, body.archive, with_for_update=True)
    if not row or not row.ready or row.owner != account.public_id or row.scope != "个人":
        raise HTTPException(403)
    keys = body.keys.split(",")
    if sorted(set(keys)) != keys:
        raise HTTPException(422)
    known = list(
        db.scalars(
            select(RestoreHolder).where(
                RestoreHolder.owner == row.owner, RestoreHolder.opaque.in_(keys)
            )
        )
    )
    holders = {r.holder for r in known}
    session = device.scope_id
    if body.action == "local":
        return RestoreState(
            code="",
            ready=not holders.difference({session})
            and (session == row.session or len(known) == len(keys)),
        )
    now = int(time.time())
    digest = hashlib.sha256(body.keys.encode()).hexdigest()
    if body.action == "request":
        if row.session == session or holders:
            raise HTTPException(409)
        db.execute(
            delete(RestoreTicket).where(
                (RestoreTicket.expires <= now)
                | ((RestoreTicket.archive == row.id) & (RestoreTicket.target == session))
            )
        )
        code = os.urandom(8).hex()
        db.add(
            RestoreTicket(
                code=code,
                archive=row.id,
                target=session,
                fingerprint=digest,
                expires=now + 120,
                approved=False,
            )
        )
        db.commit()
        return RestoreState(code=code, ready=False)
    ticket = db.get(RestoreTicket, body.code, with_for_update=True)
    if (
        not ticket
        or ticket.archive != row.id
        or ticket.fingerprint != digest
        or ticket.expires <= now
    ):
        raise HTTPException(409)
    if body.action == "cancel" and session in (row.session, ticket.target):
        db.delete(ticket)
        db.commit()
        return RestoreState(code="", ready=False)
    if holders:
        raise HTTPException(409)
    peers = list(
        db.scalars(
            select(DeviceSession)
            .where(
                DeviceSession.scope_id.in_([row.session, ticket.target]),
                DeviceSession.account_id == account.account_id,
                DeviceSession.trusted.is_(True),
                DeviceSession.expires_at > datetime.now(UTC),
            )
            .with_for_update(read=True)
        )
    )
    if len(peers) != 2:
        raise HTTPException(403)
    if body.action == "approve" and session == row.session and not ticket.approved:
        ticket.approved = True
        ticket.expires = now + 6
    elif body.action == "poll" and session == ticket.target:
        return RestoreState(code="", ready=ticket.approved)
    elif body.action == "consume" and session == ticket.target:
        if not ticket.approved:
            return RestoreState(code="", ready=False)
        db.add_all(RestoreHolder(owner=row.owner, opaque=key, holder=session) for key in keys)
        db.delete(ticket)
    else:
        raise HTTPException(403)
    db.commit()
    return RestoreState(code="", ready=True)


class FamilyRecovery(Model):
    archive: UUID
    family: UUID
    digest: str
    confirm: str


class RecoveryLine(Model):
    number: int
    available: bool
    reason: str


class RecoveryPlan(Model):
    ticket: str
    lines: list[RecoveryLine]


@router.post("/backups/family", operation_id="recoverFamily")
def recover_family(
    body: FamilyRecovery, request: Request, current: Current, db: DB
) -> RecoveryPlan:
    from .assign import roster
    from .life import LifeCopy, LifeRestore, scopes

    device, account, _ = current
    row = db.get(Archive, body.archive, with_for_update=True)
    if (
        not device.trusted
        or not row
        or not row.ready
        or (row.owner, row.scope, row.digest) != (account.public_id, str(body.family), body.digest)
    ):
        raise HTTPException(403)
    if not db.get(Family, body.family, with_for_update=True):
        raise HTTPException(403)
    pairs = roster(db, current, lock=True)
    scope = next(
        (
            s
            for s, _ in scopes(current, db, {p[0] for p in pairs.values()})
            if s.enabled and s.family == body.family
        ),
        None,
    )
    if not scope:
        raise HTTPException(403)
    _, read = storage(db, row, request.app.state.key)
    raw = bytearray()
    damaged = []
    for i in range(row.total):
        try:
            raw.extend(read(i))
        except HTTPException:
            damaged.append(str(i + 1))
    if damaged:
        raise HTTPException(409, "invalid_blocks:" + ",".join(damaged))
    if hashlib.sha256(raw).hexdigest() != row.digest:
        raise HTTPException(409, "invalid_digest")
    # Only committed, server-validated family manifests reach this path.
    doc = json.loads(raw)
    if doc["owner"] != row.owner or doc["scope"] != row.scope:
        raise HTTPException(409)
    live = {}
    for copy in db.scalars(
        select(LifeCopy)
        .where(
            LifeCopy.sender == scope.member,
            LifeCopy.recipient.in_(
                [peer for peer, pair in pairs.items() if pair[0] == scope.member]
            ),
        )
        .with_for_update()
    ):
        live.setdefault(str(copy.record), []).append(copy)
    lines, arrivals = [], []
    for number, item in enumerate(doc["items"], 1):
        copies = live.get(item["id"], [])
        latest = max((c.version for c in copies), default=None)
        matches = [c for c in copies if c.version == latest]
        ok = latest == item["version"] and all(c.content == item["body"] for c in matches)
        reason = "本人分享" if ok else ("版本已变更" if copies else "已撤回、删除或无权查看")
        lines.append(RecoveryLine(number=number, available=ok, reason=reason))
        if ok:
            arrivals.extend((c.arrival, c.version) for c in matches)
    proof = json.dumps(
        [
            str(row.id),
            row.digest,
            scope.model_dump(mode="json"),
            sorted(arrivals),
            [line.reason for line in lines],
        ]
    ).encode()
    ticket = hmac.digest(request.app.state.key, proof, "sha256").hex()
    if body.confirm:
        if not arrivals or body.confirm != ticket:
            raise HTTPException(409)
        for arrival, version in arrivals:
            db.merge(
                LifeRestore(
                    session=scope.session,
                    arrival=arrival,
                    generation=scope.generation,
                    version=version,
                )
            )
        db.commit()
    return RecoveryPlan(ticket=ticket, lines=lines)
