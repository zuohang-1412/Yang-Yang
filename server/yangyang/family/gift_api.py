"""Only a fingerprint and the consent roster leave the author's device."""

from datetime import date
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, String, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.api import verified_guardians
from yangyang.children.models import GuardianVerification
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import MaskSubject, PhotoProtection
from yangyang.identity.schema import Model

from .admin import adult
from .api import router
from .child_works import check_device
from .gift import Consent, Source, review
from .models import CoupleGrant, Family, Membership, PhotoGrant, VideoGrant


class GiftPermission(Base):
    __tablename__ = "gift_permissions"
    digest: Mapped[str] = mapped_column(String(64), primary_key=True)
    family: Mapped[UUID] = mapped_column(primary_key=True)
    recipient: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID] = mapped_column(primary_key=True)
    details: Mapped[dict] = mapped_column(JSON)
    votes: Mapped[dict] = mapped_column(JSON)
    revision: Mapped[int]


class GiftPerson(Model):
    ref: UUID


class GiftAction(Model):
    subject: str = Field(default="", max_length=36)
    creator: str = Field(default="", max_length=36)
    family: UUID
    recipient: UUID
    digest: str = Field(pattern="^[a-f0-9]{64}$")
    action: Literal["register", "healthAllow", "allow", "revoke", "preview", "confirm"]
    stamp: str = Field(default="", max_length=64)
    people: list[GiftPerson] = Field(default=[], max_length=40)
    kind: str = Field(default="", max_length=10)
    occurred: str = Field(default="", max_length=10)


class GiftSigner(Model):
    name: str
    mine: bool
    allowed: bool


class GiftItem(Model):
    measured: str
    creator: UUID
    family: UUID
    recipient: UUID
    author: str
    target: str
    kind: str
    occurred: str
    digest: str
    stamp: str
    mine: bool
    ready: bool
    bound: bool
    signers: list[GiftSigner]


class GiftMember(Model):
    ref: UUID
    name: str
    mine: bool


class GiftHome(Model):
    family_id: UUID
    name: str
    people: list[GiftMember]


class GiftBoard(Model):
    homes: list[GiftHome]
    items: list[GiftItem]


def changed():
    raise HTTPException(409, "gift_changed")


def roster(db, family, current):
    home = db.get(Family, family, with_for_update=True)
    if not home:
        changed()
    rows = {
        m.member_ref: m
        for m in db.scalars(
            select(Membership)
            .where(Membership.family_id == family)
            .order_by(Membership.member_ref)
            .with_for_update()
        )
    }
    me = next((m for m in rows.values() if m.person_id == current[2].person_id), None)
    if not me:
        changed()
    return home, rows, me


def inspect_item(db, row, scope):
    home, rows, me = scope
    refs = {UUID(x) for x in row.details["people"]} | {row.author}
    if not refs | {row.recipient} <= rows.keys() or not adult(db, rows[row.author]):
        changed()
    people = {
        k: db.get(Person, rows[k].person_id, with_for_update=True) for k in refs | {row.recipient}
    }
    subject = row.details.get("subject", "")
    if (row.details["kind"] == "身高体重变化") != bool(subject):
        changed()
    measured = people[UUID(subject)].nickname + " · " + subject[:8] if subject else ""
    owner = people[row.author].account_id
    # Never reclassify a received copy as an authored original.
    own = select(Membership.member_ref).where(Membership.person_id == rows[row.author].person_id)
    for grant in (PhotoGrant, VideoGrant, CoupleGrant):
        if db.scalar(
            select(grant.asset).where(grant.recipient.in_(own), grant.digest == row.digest).limit(1)
        ):
            changed()
    tags = set(
        db.scalars(
            select(MaskSubject.subject).where(
                MaskSubject.owner == owner, MaskSubject.digest == row.digest
            )
        )
    )
    for rule in db.scalars(
        select(PhotoProtection)
        .where(
            PhotoProtection.owner == owner,
            (PhotoProtection.digest == row.digest) | (PhotoProtection.thumbnail == row.digest),
        )
        .with_for_update(read=True)
    ):
        if rule.digest != row.digest:
            changed()
        tags.update(rule.subjects)
    if not tags <= {f"member:{row.family}:{k}" for k in refs}:
        changed()
    signers = set()
    versions = []
    for key, p in sorted(people.items()):
        if p.account_id and not db.get(Account, p.account_id).active:
            changed()
        versions.append((key, p.account_id))
        if key not in refs:
            continue
        if p.account_id:
            signers.add(key)
        if not adult(db, rows[key]):
            guardians = db.execute(
                verified_guardians()
                .where(GuardianVerification.child_id == p.person_id)
                .order_by(GuardianVerification.account_id)
                .with_for_update(read=True, of=GuardianVerification)
            ).all()
            if not guardians:
                changed()
            for g in guardians:
                ref = next(
                    (
                        k
                        for k, m in rows.items()
                        if db.get(Person, m.person_id).account_id == g.account_id and adult(db, m)
                    ),
                    None,
                )
                if not ref:
                    changed()
                signers.add(ref)
                versions.append((key, ref, g.version))
    if me.member_ref not in signers:
        changed()
    context = sha256(
        repr(
            (
                home.roster_version,
                versions,
                sorted(tags),
                row.details,
                row.author,
                row.recipient,
                row.family,
                row.digest,
            )
        ).encode()
    ).hexdigest()
    stamp = sha256(f"{context}:{row.revision}".encode()).hexdigest()
    family, target = str(row.family), str(row.recipient)
    votes = {
        str(k): Consent(family, row.digest, target, str(k), "transfer", row.revision)
        for k in signers
        if row.votes.get(str(k)) == context
    }
    source = Source(
        family,
        row.digest,
        str(row.author),
        str(row.author),
        row.details["occurred"],
        frozenset(map(str, signers)),
        frozenset(),
    )
    try:
        review(source, family, target, votes)
        ready = True
    except PermissionError:
        ready = False
    item = GiftItem(
        measured=measured,
        creator=row.author,
        family=row.family,
        recipient=row.recipient,
        author=people[row.author].nickname,
        target=people[row.recipient].nickname,
        kind=row.details["kind"],
        occurred=source.occurred,
        digest=row.digest,
        stamp=stamp,
        mine=me.member_ref == row.author,
        ready=ready,
        bound=bool(people[row.recipient].account_id),
        signers=[
            GiftSigner(
                name=db.get(Person, rows[k].person_id).nickname,
                mine=k == me.member_ref,
                allowed=str(k) in votes,
            )
            for k in sorted(signers)
        ],
    )
    return item, context


@router.get("/gifts", operation_id="giftBoard")
def gift_board(current: Current, db: DB, response: Response) -> GiftBoard:
    check_device(current, response)
    result = []
    homes = []
    for fid in db.scalars(
        select(Membership.family_id)
        .where(Membership.person_id == current[2].person_id)
        .order_by(Membership.family_id)
    ):
        scope = roster(db, fid, current)
        h, rows, me = scope
        people = (
            [
                GiftMember(ref=k, name=db.get(Person, m.person_id).nickname, mine=m == me)
                for k, m in rows.items()
            ]
            if adult(db, me)
            else []
        )
        homes.append(GiftHome(family_id=fid, name=h.name, people=people))
        for row in db.scalars(select(GiftPermission).where(GiftPermission.family == fid)):
            try:
                result.append(inspect_item(db, row, scope)[0])
            except HTTPException as exc:
                if exc.status_code != 409:
                    raise
    return GiftBoard(items=result, homes=homes)


@router.post("/gifts", operation_id="giftAction")
def gift_action(body: GiftAction, current: Current, db: DB, response: Response) -> GiftItem:
    check_device(current, response)
    lock_self(db, current)
    scope = roster(db, body.family, current)
    me = scope[2].member_ref
    try:
        author = me if body.action == "register" else UUID(body.creator)
    except ValueError:
        changed()
    row = db.get(
        GiftPermission, (body.digest, body.family, body.recipient, author), with_for_update=True
    )
    if body.action == "register":
        try:
            day = date.fromisoformat(body.occurred)
        except ValueError:
            changed()
        if (
            row
            or day > date.today()
            or day.isoformat() != body.occurred
            or body.kind not in ("影像", "成长里程碑", "身高体重变化", "家书", "语音")
            or me == body.recipient
        ):
            changed()
        if (body.kind == "身高体重变化") != bool(body.subject):
            changed()
        refs = {str(p.ref) for p in body.people}
        if body.subject:
            if body.subject not in {str(ref) for ref in scope[1]}:
                changed()
            refs.add(body.subject)
        row = GiftPermission(
            family=body.family,
            author=me,
            recipient=body.recipient,
            digest=body.digest,
            revision=1,
            votes={},
            details={
                "kind": body.kind,
                "occurred": body.occurred,
                "people": sorted(refs),
                "subject": body.subject,
            },
        )
        for other in db.scalars(
            select(GiftPermission).where(
                GiftPermission.family == body.family,
                GiftPermission.author == me,
                GiftPermission.digest == body.digest,
            )
        ):
            if other.details != row.details:
                changed()
        db.add(row)
    if not row or row.family != body.family or row.recipient != body.recipient:
        changed()
    item, context = inspect_item(db, row, scope)
    if body.action != "register" and item.stamp != body.stamp:
        changed()
    if body.action in ("allow", "healthAllow", "revoke"):
        if body.action != "revoke" and (body.action == "healthAllow") != bool(item.measured):
            changed()
        row.votes = {**row.votes, str(me): context if body.action != "revoke" else ""}
        row.revision += 1
        item, _ = inspect_item(db, row, scope)
    elif body.action in ("preview", "confirm") and (
        not item.mine or not item.ready or (body.action == "confirm" and not item.bound)
    ):
        changed()
    db.commit()
    return item


class GiftSelection(Model):
    digest: str = Field(pattern="^[a-f0-9]{64}$")
    stamp: str = Field(pattern="^[a-f0-9]{64}$")


class GiftReview(Model):
    family: UUID
    recipient: UUID
    confirm: bool
    entries: list[GiftSelection] = Field(min_length=1, max_length=40)


@router.post("/gifts/review", operation_id="reviewGift")
def review_gift(body: GiftReview, current: Current, db: DB, response: Response) -> GiftBoard:
    check_device(current, response)
    lock_self(db, current)
    scope = roster(db, body.family, current)
    entries = {e.digest: e.stamp for e in body.entries}
    if len(entries) != len(body.entries):
        changed()
    items = []
    for key, stamp in sorted(entries.items()):
        row = db.get(
            GiftPermission,
            (key, body.family, body.recipient, scope[2].member_ref),
            with_for_update=True,
        )
        if not row or row.family != body.family or row.recipient != body.recipient:
            changed()
        item, _ = inspect_item(db, row, scope)
        if (
            not item.mine
            or not item.ready
            or item.stamp != stamp
            or (body.confirm and not item.bound)
        ):
            changed()
        items.append(item)
    return GiftBoard(items=items, homes=[])
