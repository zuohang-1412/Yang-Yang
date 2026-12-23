from uuid import UUID

from fastapi import HTTPException
from pydantic import Field
from sqlalchemy import BigInteger, ForeignKey, Identity, delete, func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.database import Base
from yangyang.identity.api import DB, Current, QuotaUpload, Usage, sample_usage
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import families, router
from .assign import roster
from .models import Family, Membership


class LifeCopy(Base):
    __tablename__ = "life_copies"
    arrival: Mapped[int] = mapped_column(BigInteger, Identity())
    sender: Mapped[UUID] = mapped_column(
        ForeignKey("memberships.member_ref", ondelete="CASCADE"), primary_key=True
    )
    recipient: Mapped[UUID] = mapped_column(
        ForeignKey("memberships.member_ref", ondelete="CASCADE"), primary_key=True
    )
    record: Mapped[UUID] = mapped_column(primary_key=True)
    version: Mapped[int]
    content: Mapped[str]


class LifeReader(Model):
    public_id: str


class LifeCheck(Model):
    author: str
    family: UUID
    roster_version: int
    record: UUID
    version: int = Field(ge=0, le=2147483647)
    readers: list[LifeReader] = Field(min_length=1, max_length=100)


class LifeRequest(LifeCheck):
    content: str = Field(min_length=1, max_length=20000, pattern=r"^[^\x00]+$")


class LifeItem(Model):
    family: UUID
    record: UUID
    version: int
    content: str
    incoming: bool
    peer: str


class LifeAccess(Base):
    __tablename__ = "life_access"
    session: Mapped[UUID] = mapped_column(
        ForeignKey("device_sessions.scope_id", ondelete="CASCADE"), primary_key=True
    )
    member: Mapped[UUID] = mapped_column(
        ForeignKey("memberships.member_ref", ondelete="CASCADE"), primary_key=True
    )
    revision: Mapped[int]
    generation: Mapped[int]
    after: Mapped[int | None] = mapped_column(BigInteger)


class LifeRestore(Base):
    __tablename__ = "life_restore"
    session: Mapped[UUID] = mapped_column(
        ForeignKey("device_sessions.scope_id", ondelete="CASCADE"), primary_key=True
    )
    arrival: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    generation: Mapped[int]
    version: Mapped[int]


class LifeScope(Model):
    session: UUID
    device: str
    account: str
    family: UUID
    name: str
    member: UUID
    revision: int
    generation: int
    enabled: bool


def scopes(current, db, own):
    session, actor, _ = current
    for member in db.scalars(select(Membership).where(Membership.member_ref.in_(own))):
        home = db.get(Family, member.family_id)
        access = db.get(LifeAccess, (session.scope_id, member.member_ref))
        enabled = bool(
            access and access.revision == home.roster_version and access.after is not None
        )
        yield (
            LifeScope(
                session=session.scope_id,
                device=session.device,
                account=actor.public_id,
                family=home.family_id,
                name=home.name,
                member=member.member_ref,
                revision=home.roster_version,
                generation=access.generation if access else 0,
                enabled=enabled,
            ),
            access,
        )


@router.post("/life/scope", operation_id="changeLifeScope")
def change_scope(body: LifeScope, current: Current, db: DB) -> LifeScope:
    # Serialize against uploads and roster changes before taking the initial watermark.
    denied = HTTPException(409, "scope_changed")
    if not current[0].trusted or not db.get(Family, body.family, with_for_update=True):
        raise denied
    own = {v[0] for v in roster(db, current, lock=True).values()}
    for scope, _ in scopes(current, db, own):
        if scope.member != body.member:
            continue
        if body == scope or body.model_copy(update={"generation": body.generation + 1}) == scope:
            return scope
        if body.model_copy(update={"enabled": scope.enabled}) != scope:
            raise denied
        after = None
        if body.enabled:
            after = db.scalar(select(func.max(LifeCopy.arrival))) or 0
        db.merge(
            LifeAccess(
                session=scope.session,
                member=scope.member,
                revision=scope.revision,
                generation=scope.generation + 1,
                after=after,
            )
        )
        db.commit()
        return body.model_copy(update={"generation": scope.generation + 1})
    raise denied


class LifeBoard(Model):
    items: list[LifeItem]
    scopes: list[LifeScope]


@router.get("/life", operation_id="lifeBoard")
def life_board(current: Current, db: DB) -> LifeBoard:
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    pairs = roster(db, current)
    own = {v[0] for v in pairs.values()}
    choices = list(scopes(current, db, own))
    items = [
        LifeItem(
            family=family,
            record=row.record,
            version=row.version,
            content=row.content,
            incoming=incoming,
            peer=pairs[peer][1],
        )
        for row, family, incoming, peer in visible_copies(current, db, pairs, own)
    ]
    return LifeBoard(items=items, scopes=[s for s, _ in choices])


def visible_copies(current, db, pairs, own):
    # Recheck the live grant and roster in the same statement that reads the text.
    visible = (
        select(LifeCopy, Membership.family_id)
        .join(
            LifeAccess,
            (LifeCopy.sender == LifeAccess.member) | (LifeCopy.recipient == LifeAccess.member),
        )
        .join(Membership, Membership.member_ref == LifeAccess.member)
        .join(Family, Family.family_id == Membership.family_id)
        .where(
            LifeAccess.session == current[0].scope_id,
            LifeAccess.member.in_(own),
            LifeAccess.revision == Family.roster_version,
            LifeAccess.after.is_not(None),
            (LifeCopy.arrival > LifeAccess.after)
            | (
                (LifeCopy.sender == LifeAccess.member)
                & select(LifeRestore.session)
                .where(
                    LifeRestore.session == LifeAccess.session,
                    LifeRestore.arrival == LifeCopy.arrival,
                    LifeRestore.generation == LifeAccess.generation,
                    LifeRestore.version == LifeCopy.version,
                )
                .exists()
            ),
        )
    )
    for row, family_id in db.execute(visible):
        incoming = row.recipient in own
        peer, me = (row.sender, row.recipient) if incoming else (row.recipient, row.sender)
        if peer in pairs and pairs[peer][0] == me:
            yield row, family_id, incoming, peer


class MemberGrant(Model):
    family: UUID
    home: str
    public_id: str
    nickname: str
    relation: str
    can_send: bool


class MemberGrants(Model):
    items: list[MemberGrant]


SEND_ROLES = ("partner", "parent", "elder")


@router.get("/life/grants", operation_id="memberGrants")
def member_grants(current: Current, db: DB) -> MemberGrants:
    pairs = roster(db, current)
    eligible = set(
        db.execute(
            select(Membership.family_id, Account.public_id)
            .join_from(Membership, Person, Membership.person_id == Person.person_id)
            .join(Account, Person.account_id == Account.account_id)
            .where(Membership.member_ref.in_(pairs.keys()), Account.active)
        ).all()
    )
    return MemberGrants(
        items=[
            MemberGrant(
                family=h.family_id,
                home=h.name,
                public_id=m.profile.yangyang_id,
                nickname=m.profile.nickname,
                relation=m.relation,
                can_send=current[0].trusted
                and m.relation in SEND_ROLES
                and (h.family_id, m.profile.yangyang_id) in eligible,
            )
            for h in families(current, db).items
            for m in h.members
            if m.relation != "me"
        ]
    )


def checked_targets(body: LifeCheck, current, db):
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    if db.get(LifeStop, lock_author(body, current, db)):
        raise HTTPException(409, "sharing_stopped")
    readers = [r.public_id for r in body.readers]
    denied = HTTPException(409, "scope_changed")
    if body.author != current[1].public_id or len(set(readers)) != len(readers):
        raise denied
    home = db.get(Family, body.family, with_for_update=True)
    if not home or home.roster_version != body.roster_version:
        raise denied
    pairs = roster(db, current, lock=True)
    scope = next((f for f in families(current, db).items if f.family_id == body.family), None)
    if not scope or not set(readers) <= {
        m.profile.yangyang_id for m in scope.members if m.relation in SEND_ROLES
    }:
        raise denied
    targets = dict(
        db.execute(
            select(Account.public_id, Membership.member_ref)
            .join_from(Membership, Person, Membership.person_id == Person.person_id)
            .join(Account, Person.account_id == Account.account_id)
            .where(
                Membership.family_id == body.family,
                Account.active,
                Account.public_id.in_(readers),
            )
            .with_for_update()
        ).all()
    )
    if len(targets) != len(readers) or not set(targets.values()) <= pairs.keys():
        raise denied
    return pairs, targets


@router.post("/life/check", operation_id="checkLife")
def check_life(body: LifeCheck, current: Current, db: DB) -> LifeCheck:
    checked_targets(body, current, db)
    return body


@router.post("/life", operation_id="syncLife")
def sync_life(body: LifeRequest, current: Current, db: DB) -> LifeBoard:
    pairs, targets = checked_targets(body, current, db)
    denied = HTTPException(409, "scope_changed")
    for ref in targets.values():
        key = (pairs[ref][0], ref, body.record)
        row = db.get(LifeCopy, key)
        if row and (
            row.version > body.version
            or (row.version == body.version and row.content != body.content)
        ):
            raise denied
        db.merge(
            LifeCopy(
                sender=key[0],
                recipient=ref,
                record=body.record,
                version=body.version,
                content=body.content,
            )
        )
    db.flush()
    result = life_board(current, db)
    db.commit()
    return result


class LifeStop(Base):
    __tablename__ = "life_stops"
    author: Mapped[UUID] = mapped_column(primary_key=True)
    record: Mapped[UUID] = mapped_column(primary_key=True)


class StopLife(Model):
    author: str
    record: UUID


class StopReceipt(Model):
    record: UUID


def lock_author(body, current, db):
    actor = current[1]
    if actor.public_id != body.author or not db.scalar(
        select(Account.account_id)
        .where(Account.account_id == actor.account_id, Account.active)
        .with_for_update()
    ):
        raise HTTPException(409, "scope_changed")
    return actor.account_id, body.record


@router.post("/life/stop", operation_id="stopLife")
def stop_life(body: StopLife, current: Current, db: DB) -> StopReceipt:
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    author, record = lock_author(body, current, db)
    db.merge(LifeStop(author=author, record=record))
    own = select(Membership.member_ref).where(Membership.person_id == current[2].person_id)
    db.execute(delete(LifeCopy).where(LifeCopy.record == record, LifeCopy.sender.in_(own)))
    db.commit()
    return StopReceipt(record=record)


class ForegroundText(Model):
    scope: LifeScope
    text: LifeRequest


class ForegroundSample(Model):
    scope: LifeScope
    upload: QuotaUpload


def verify_foreground(scope, current, db):
    denied = HTTPException(409, "scope_changed")
    if not current[0].trusted or not db.get(Family, scope.family, with_for_update=True):
        raise denied
    own = {v[0] for v in roster(db, current, lock=True).values()}
    if not scope.enabled or not any(s == scope for s, _ in scopes(current, db, own)):
        raise denied


@router.post("/life/foreground", operation_id="foregroundText")
def foreground_text(body: ForegroundText, current: Current, db: DB) -> LifeBoard:
    if body.scope.family != body.text.family:
        raise HTTPException(409, "scope_changed")
    lock_author(body.text, current, db)
    verify_foreground(body.scope, current, db)
    return sync_life(body.text, current, db)


@router.post("/life/sample", operation_id="foregroundSample")
def foreground_sample(body: ForegroundSample, current: Current, db: DB) -> Usage:
    db.execute(
        select(Account.account_id)
        .where(Account.account_id == current[1].account_id)
        .with_for_update()
    )
    verify_foreground(body.scope, current, db)
    return sample_usage(db, current, body.upload)


@router.post("/life/verify", operation_id="verifyForeground")
def verify_scope(body: LifeScope, current: Current, db: DB) -> LifeScope:
    verify_foreground(body, current, db)
    return body
