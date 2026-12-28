"""Explicitly sent invitations carry encrypted previews."""

import base64
import hmac
import json
import os
from datetime import date
from hashlib import sha256
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import JSON, String, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.api import verified_guardians
from yangyang.children.models import ChildManager, GuardianVerification
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_account_session
from yangyang.identity.models import Account, Person
from yangyang.identity.records import MaskSubject, PhotoProtection
from yangyang.identity.schema import Model

from .admin import adult
from .api import router
from .child_works import WorkReader, check_device, links, reader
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
    action: Literal[
        "register",
        "healthAllow",
        "allow",
        "revoke",
        "allowExport",
        "revokeExport",
        "preview",
        "confirm",
    ]
    stamp: str = Field(default="", max_length=64)
    people: list[GiftPerson] = Field(default=[], max_length=40)
    kind: str = Field(default="", max_length=10)
    occurred: str = Field(default="", max_length=10)


class GiftSigner(Model):
    name: str
    mine: bool
    allowed: bool
    export_allowed: bool = False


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


class Invitation(Base):
    __tablename__ = "gift_invitations"
    ref: Mapped[str] = mapped_column(String(64), primary_key=True)
    family: Mapped[UUID]
    author: Mapped[UUID]
    recipient: Mapped[UUID]
    event: Mapped[str]
    entries: Mapped[dict] = mapped_column(JSON)
    state: Mapped[str]
    payload: Mapped[bytes] = mapped_column(deferred=True)


class ReceivedGift(Base):
    __tablename__ = "received_gifts"
    ref: Mapped[str] = mapped_column(String(64), primary_key=True)
    owner: Mapped[UUID] = mapped_column(index=True)
    payload: Mapped[bytes] = mapped_column(deferred=True)


class GiftNotice(Model):
    delivered: bool = False
    envelope: str = ""
    due: str = ""
    withdrawn: bool = False
    ref: str
    family: UUID
    recipient: UUID
    event: str
    peer: str
    outgoing: bool
    later: bool


class GiftBoard(Model):
    archives: list[GiftNotice] = Field(default=[])
    invitations: list[GiftNotice] = Field(default=[])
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


def locked_roster(db, family, current):
    # Never hold one participant's person lock while waiting on the family.
    # Concurrent sender and recipient operations both need the other person.
    account = lock_account_session(db, current)
    db.refresh(current[0])
    if not current[0].trusted:
        changed()
    scope = roster(db, family, current)
    db.refresh(current[2], with_for_update={"read": True})
    if current[2].account_id != account.account_id:
        changed()
    return scope


def inspect_item(db, row, scope, *, recipient_view=False):
    home, rows, me = scope
    refs = {UUID(x) for x in row.details["people"]} | {row.author}
    if not refs | {row.recipient} <= rows.keys() or not adult(db, rows[row.author]):
        changed()
    people = {
        k: db.get(Person, rows[k].person_id, with_for_update={"read": True}, populate_existing=True)
        for k in refs | {row.recipient}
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
    if me.member_ref not in signers and not (recipient_view and me.member_ref == row.recipient):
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
                export_allowed=row.votes.get(f"export:{k}") == context,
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
    notices = []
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
        for invite in db.scalars(
            select(Invitation).where(
                Invitation.family == fid,
                (Invitation.state != "withdrawn")
                | ((Invitation.event == "未来信") & (Invitation.author == me.member_ref)),
                (Invitation.author == me.member_ref) | (Invitation.recipient == me.member_ref),
            )
        ):
            outgoing = invite.author == me.member_ref
            if not outgoing and invite.state in ("declined", "delivered"):
                continue
            if not outgoing:
                try:
                    checked_entries(db, scope, invite)
                except HTTPException as exc:
                    if exc.status_code != 409:
                        raise
                    continue
            peer = invite.recipient if outgoing else invite.author
            name = db.get(Person, rows[peer].person_id).nickname if peer in rows else "原成员"
            notices.append(
                GiftNotice(
                    ref=invite.ref,
                    family=fid,
                    recipient=invite.recipient,
                    event=invite.event,
                    peer=f"{name} · {str(peer)[:8]}",
                    envelope=invite.entries.get("envelope", "") if outgoing else "",
                    due=invite.entries.get("due", ""),
                    withdrawn=invite.state == "withdrawn",
                    outgoing=outgoing,
                    delivered=invite.state == "delivered",
                    later=not outgoing and invite.state == "later",
                )
            )
    archives = [
        GiftNotice(
            ref=i.ref,
            family=i.family,
            recipient=i.recipient,
            event=i.event,
            peer=str(i.author)[:8],
            outgoing=False,
            later=False,
            delivered=True,
        )
        for i in db.scalars(
            select(Invitation)
            .join(ReceivedGift, ReceivedGift.ref == Invitation.ref)
            .where(ReceivedGift.owner == current[2].person_id)
        )
    ]
    return GiftBoard(items=result, homes=homes, invitations=notices, archives=archives)


@router.post("/gifts", operation_id="giftAction")
def gift_action(body: GiftAction, current: Current, db: DB, response: Response) -> GiftItem:
    check_device(current, response)
    scope = locked_roster(db, body.family, current)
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
            or body.kind not in ("影像", "视频", "成长里程碑", "身高体重变化", "家书", "语音")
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
    if body.action in ("allowExport", "revokeExport"):
        row.votes = {**row.votes, f"export:{me}": context if body.action == "allowExport" else ""}
        row.revision += 1
        item, _ = inspect_item(db, row, scope)
    elif body.action in ("allow", "healthAllow", "revoke"):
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
    scope = locked_roster(db, body.family, current)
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


class GiftUpload(GiftSelection):
    value: str = Field(min_length=1, max_length=1398104)


class GiftInvite(Model):
    family: UUID
    recipient: UUID
    action: Literal[
        "send",
        "view",
        "later",
        "decline",
        "withdraw",
        "check",
        "accept",
        "archive",
        "export",
        "letter",
    ]
    proof: str = Field(default="", max_length=64, pattern="^[a-f0-9]*$")
    selected: str = Field(default="", max_length=2600)
    readers: list[WorkReader] = Field(default=[], max_length=1)
    kind: str = Field(default="", max_length=4)
    due: str = Field(default="", max_length=10)
    content: str = Field(default="", max_length=1400000)
    ref: str = Field(default="", max_length=64)
    request_id: str = Field(default="", max_length=36)
    entries: list[GiftUpload] = Field(default=[], max_length=40)
    event: str = Field(default="", max_length=12)


class GiftPage(Model):
    digest: str
    author: str
    recorder: str
    source: str
    kind: str
    occurred: str
    value: str


class GiftReceipt(Model):
    proof: str = ""
    ref: str
    pages: list[GiftPage] = Field(default=[])


def checked_entries(db, scope, invite):
    if invite.event == "未来信":
        details = invite.entries
        verify_reader(db, scope, invite.author, invite.recipient, WorkReader(**details["reader"]))
        return {}
    result = {}
    for key, stamp in sorted(invite.entries.items()):
        row = db.get(
            GiftPermission,
            (key, invite.family, invite.recipient, invite.author),
            with_for_update=True,
        )
        if not row:
            changed()
        item, _ = inspect_item(db, row, scope, recipient_view=True)
        if not item.ready or not item.bound or item.stamp != stamp:
            changed()
        result[key] = item
    return result


def verify_reader(db, scope, author, target, expected):
    home, rows, _ = scope
    if author not in rows or target not in rows or author == target:
        changed()
    # Do not lock unrelated accounts after acquiring the family lock.
    # The recipient holds their own account lock when accepting.
    for r in db.execute(
        links()
        .where(
            Family.family_id == home.family_id,
            ChildManager.child_id == rows[author].person_id,
            Account.public_id == expected.public_id,
        )
        .with_for_update(read=True, of=[ChildManager, GuardianVerification, Person])
    ):
        if r.child_member == author and r.parent_member == target and reader(r) == expected:
            return
    changed()


def seal(cipher, ref, value):
    nonce = os.urandom(12)
    return nonce + cipher.encrypt(nonce, json.dumps(value).encode(), ref.encode())


def unpack(cipher, inv):
    data = inv.payload
    return json.loads(cipher.decrypt(data[:12], data[12:], inv.ref.encode()))


def send_letter(db, scope, body, cipher):
    me = scope[2].member_ref
    if (
        len(body.readers) != 1
        or body.kind not in ("文字", "语音", "视频")
        or not body.content.strip()
    ):
        changed()
    verify_reader(db, scope, me, body.recipient, body.readers[0])
    try:
        due = date.fromisoformat(body.due)
        raw = (
            body.content.encode()
            if body.kind == "文字"
            else base64.b64decode(body.content, validate=True)
        )
    except ValueError:
        changed()
    if due.isoformat() != body.due or due > date.today() or len(raw) > 1048576:
        changed()
    digest = sha256(raw).hexdigest()
    if len(body.request_id) != 32 or any(c not in "0123456789abcdef" for c in body.request_id):
        changed()
    ref = sha256(repr(("letter", scope[2].person_id, body.request_id)).encode()).hexdigest()
    details = {
        "envelope": body.request_id,
        "reader": body.readers[0].model_dump(mode="json"),
        "digest": digest,
        "kind": body.kind,
        "due": body.due,
    }
    old = db.get(Invitation, ref)
    if old:
        if old.entries != details or old.state == "withdrawn":
            changed()
        return GiftReceipt(ref=ref)
    db.add(
        Invitation(
            ref=ref,
            author=me,
            family=body.family,
            recipient=body.recipient,
            entries=details,
            event="未来信",
            state="pending",
            payload=seal(cipher, ref, {digest: body.content}),
        )
    )
    db.commit()
    return GiftReceipt(ref=ref)


def pages_for(db, scope, invite, items, cipher):
    values = unpack(cipher, invite)
    name = db.get(Person, scope[1][invite.author].person_id).nickname
    source = f"{scope[0].name} · {invite.family} · {invite.event} · {invite.author} · {invite.ref}"
    result = []
    for k, value in values.items():
        if invite.event == "未来信":
            kind, when = invite.entries["kind"], invite.entries["due"]
        else:
            kind, when = items[k].kind, items[k].occurred
        result.append(
            GiftPage(
                kind=kind,
                occurred=when,
                value=value,
                digest=k,
                author=name,
                recorder=name,
                source=source,
            )
        )
    return result


def export_pages(db, current, body, cipher):
    # A copy survives family changes. Export requires separate, current votes.
    saved = db.get(ReceivedGift, body.ref)
    invite = db.get(Invitation, body.ref)
    if (
        not saved
        or not invite
        or saved.owner != current[2].person_id
        or (body.family, body.recipient) != (invite.family, invite.recipient)
    ):
        changed()
    empty = GiftReceipt(ref=body.ref)
    if invite.event == "未来信" or not db.scalar(
        select(Membership.member_ref).where(
            Membership.family_id == body.family,
            Membership.member_ref == body.recipient,
            Membership.person_id == saved.owner,
        )
    ):
        return empty
    scope = locked_roster(db, body.family, current)
    if scope[2].member_ref != body.recipient:
        changed()
    from yangyang.children.independent import my_age_mode

    mode = my_age_mode(current, db)
    if mode.mode and not (mode.mode == "ordinary" and mode.independent):
        changed()
    data = unpack(cipher, saved)
    if (data["family"], data["recipient"]) != (str(body.family), str(body.recipient)):
        changed()
    result = []
    for page in data["pages"]:
        row = db.get(
            GiftPermission,
            (page["digest"], body.family, body.recipient, invite.author),
            with_for_update=True,
        )
        if not row:
            continue
        try:
            item, _ = inspect_item(db, row, scope, recipient_view=True)
        except HTTPException as exc:
            if exc.status_code != 409:
                raise
            continue
        if item.bound and item.signers and all(s.export_allowed for s in item.signers):
            result.append(page)
    return GiftReceipt(ref=body.ref, pages=result)


@router.post("/gifts/invite", operation_id="giftInvite")
def gift_invite(
    body: GiftInvite, current: Current, db: DB, response: Response, request: Request
) -> GiftReceipt:
    check_device(current, response)
    copy_cipher = AESGCM(hmac.digest(request.app.state.key, b"gift-copy-v1", "sha256"))
    if body.action == "export":
        return export_pages(db, current, body, copy_cipher)
    chosen = body.selected.split(",")
    if body.action in ("archive", "accept"):
        lock_account_session(db, current)
        db.refresh(current[0])
        if not current[0].trusted:
            changed()
        saved = db.get(ReceivedGift, body.ref)
        if saved:
            db.refresh(current[2], with_for_update={"read": True})
            if (
                current[2].account_id != current[1].account_id
                or saved.owner != current[2].person_id
            ):
                changed()
            data = unpack(copy_cipher, saved)
            if str(body.family) != data["family"] or str(body.recipient) != data["recipient"]:
                changed()
            if body.action == "archive":
                return GiftReceipt(ref=body.ref, pages=data["pages"])
            if (
                sorted(chosen) != sorted(p["digest"] for p in data["pages"])
                or body.proof != data["proof"]
            ):
                changed()
            return GiftReceipt(ref=body.ref)
        if body.action == "archive":
            changed()
    scope = locked_roster(db, body.family, current)
    me = scope[2].member_ref
    cipher = AESGCM(hmac.digest(request.app.state.key, b"gift-preview-v1", "sha256"))
    if body.action == "letter":
        return send_letter(db, scope, body, cipher)
    if body.action == "send":
        entries = {e.digest: e.stamp for e in body.entries}
        if (
            not entries
            or len(entries) != len(body.entries)
            or body.event not in ("成年", "毕业", "结婚", "其他纪念日")
        ):
            changed()
        # Family row serializes retries. A new request ID or a new order cannot reset refusal.
        ref = sha256(repr((body.family, me, body.recipient, sorted(entries))).encode()).hexdigest()
        invite = Invitation(
            ref=ref,
            family=body.family,
            author=me,
            recipient=body.recipient,
            event=body.event,
            entries=entries,
            state="pending",
        )
        items = checked_entries(db, scope, invite)
        values = {}
        for entry in body.entries:
            try:
                raw = (
                    base64.b64decode(entry.value, validate=True)
                    if items[entry.digest].kind in ("影像", "语音", "视频")
                    else entry.value.encode()
                )
            except ValueError:
                changed()
            if len(raw) > 1048576 or sha256(raw).hexdigest() != entry.digest:
                changed()
            values[entry.digest] = entry.value
        previous = db.get(Invitation, ref)
        if previous:
            if previous.entries != entries or previous.event != body.event:
                changed()
            return GiftReceipt(ref=ref)
        nonce = os.urandom(12)
        invite.payload = nonce + cipher.encrypt(nonce, json.dumps(values).encode(), ref.encode())
        db.add(invite)
    else:
        invite = db.get(Invitation, body.ref, with_for_update=True)
        if not invite or invite.family != body.family or invite.recipient != body.recipient:
            changed()
        if invite.state == "delivered":
            changed()
        if body.action == "withdraw":
            if me != invite.author:
                changed()
            invite.state = "withdrawn"
            invite.payload = b""
        else:
            if me != invite.recipient or invite.state == "withdrawn":
                changed()
            if invite.state == "declined":
                if body.action != "decline":
                    changed()
                return GiftReceipt(ref=invite.ref)
            items = checked_entries(db, scope, invite)
            if body.action in ("view", "accept"):
                pages = pages_for(db, scope, invite, items, cipher)
                proof = hmac.digest(
                    request.app.state.key,
                    (
                        "preview:"
                        + invite.ref
                        + str(current[2].person_id)
                        + json.dumps([p.model_dump() for p in pages])
                    ).encode(),
                    "sha256",
                ).hex()
                if body.action == "view":
                    return GiftReceipt(ref=invite.ref, pages=pages, proof=proof)
                selected = [p.model_dump() for p in pages if p.digest in chosen]
                if (
                    not selected
                    or len(selected) != len(chosen)
                    or not hmac.compare_digest(body.proof, proof)
                ):
                    changed()
                archive = {
                    "family": str(invite.family),
                    "recipient": str(me),
                    "proof": proof,
                    "pages": selected,
                }
                db.add(
                    ReceivedGift(
                        ref=invite.ref,
                        owner=current[2].person_id,
                        payload=seal(copy_cipher, invite.ref, archive),
                    )
                )
                invite.payload = b""
                invite.state = "delivered"
            if body.action == "later":
                invite.state = "later"
            if body.action == "decline":
                invite.state = "declined"
                invite.payload = b""
    result = GiftReceipt(ref=invite.ref)
    db.commit()
    return result
