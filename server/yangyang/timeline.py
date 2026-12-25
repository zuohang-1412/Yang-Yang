"""Read-only metadata. No bearer tickets, private files or recipient lists."""

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select

from .children.growth import history, scopes
from .family.admin import adult
from .family.life import roster, visible_copies
from .family.models import CoupleGrant, Family, GiftCopy, Membership, PhotoGrant, VideoGrant
from .family.photos import PhotoScope, active_access, couple_scope
from .identity.api import DB, Current
from .identity.models import Person
from .identity.schema import Model

router = APIRouter()


class TimelineItem(Model):
    family: str
    member: str
    label: str
    kind: str
    title: str
    date: str
    download: bool


class TimelineBoard(Model):
    owner: str
    items: list[TimelineItem]


def incoming(db, current):
    homes = db.execute(
        select(Membership, Family.name)
        .join(Family)
        .where(Membership.person_id == current[2].person_id)
        .order_by(Membership.family_id)
    )
    for me, name in homes:
        if not adult(db, me):
            continue
        scope = PhotoScope(family=me.family_id, member=me.member_ref)
        people, pair, directions = couple_scope(scope, current, db)
        for grant, kind in ((PhotoGrant, "照片"), (VideoGrant, "视频"), (CoupleGrant, "合影")):
            query = select(grant.sender, grant.shared_at, grant.access, grant.asset).where(
                grant.family == scope.family,
                grant.recipient == scope.member,
                grant.target == current[0].scope_id,
                grant.access.in_(active_access(grant)),
            )
            if grant is CoupleGrant:
                if not pair:
                    continue
                query = query.where(grant.relation == pair.invitation_id, grant.access == "preview")
            for sender, date, access, asset in db.execute(query):
                if sender not in people or (
                    grant is CoupleGrant and directions.get(sender) != scope.member
                ):
                    continue
                person = db.get(Person, people[sender])
                yield TimelineItem(
                    family=str(scope.family),
                    member=str(sender),
                    label=f"{person.nickname} · {name}",
                    kind=kind,
                    title=f"收到{kind} #{str(asset)[:8]}",
                    date=date.isoformat() if date else "",
                    download=access == "original",
                )


@router.get("/v1/timeline", operation_id="timelineBoard")
def timeline(request: Request, current: Current, db: DB) -> TimelineBoard:
    device, account, person = current
    if not device.trusted:
        raise HTTPException(403, "trusted_device_required")
    items = list(incoming(db, current))
    pairs = roster(db, current)
    own = {v[0] for v in pairs.values()}
    for row, family, received, peer in visible_copies(current, db, pairs, own):
        if not received:
            continue
        header, _, body = row.content.partition("\n")
        kind, _, date = header.partition(" · ")
        dated = kind in {"日记", "时光日记", "健康", "日程", "影像"} and date
        items.append(
            TimelineItem(
                family=str(family),
                member=str(peer),
                label=pairs[peer][1],
                kind="家庭回忆",
                title=(body if dated else row.content)[:100],
                date=date if dated else "",
                download=False,
            )
        )
    key = request.app.state.key
    for member, home, name, _, _ in scopes(db, account.account_id, key):
        for record in history(db, member, account.account_id, key):
            items.append(
                TimelineItem(
                    family=str(home.family_id),
                    member=str(member.member_ref),
                    label=f"{name} · {home.name}",
                    kind="成长",
                    title=record.fact or {"walk": "散步", "read": "共读"}[record.activity],
                    date=record.created_at,
                    download=False,
                )
            )
    for copy in db.scalars(
        select(GiftCopy).where(
            GiftCopy.owner == person.person_id,
            GiftCopy.accepted_at <= func.now(),
            GiftCopy.removed_at.is_(None),
        )
    ):
        items.append(
            TimelineItem(
                family="",
                member="",
                label="自己",
                kind="成长礼",
                title=copy.title,
                date=copy.accepted_at.isoformat(),
                download=False,
            )
        )
    return TimelineBoard(owner=account.public_id, items=items)


class ArchiveText(Model):
    copy_id: str
    title: str
    byline: str
    body: str
    accepted: str
    missing: bool


class ArchiveBoard(Model):
    owner: str
    texts: list[ArchiveText]


@router.get("/v1/archive/texts", operation_id="archiveTexts")
def archive_texts(current: Current, db: DB) -> ArchiveBoard:
    device, account, person = current
    if not device.trusted:
        raise HTTPException(403, "trusted_device_required")
    texts = []
    for copy in db.scalars(
        select(GiftCopy).where(
            GiftCopy.owner == person.person_id,
            GiftCopy.accepted_at <= func.now(),
            GiftCopy.removed_at.is_(None),
        )
    ):
        # Only server-maintained, copy-specific export approvals count.
        if not copy.byline or not copy.byline.strip() or not copy.title.strip():
            continue
        if not all(
            isinstance(group, list)
            and group
            and all(isinstance(ref, str) and ref.strip() for ref in group)
            for group in (copy.subjects, copy.exporters)
        ):
            continue
        if set(copy.subjects) <= set(copy.exporters):
            texts.append(
                ArchiveText(
                    copy_id=str(copy.id),
                    title=copy.title,
                    byline=copy.byline,
                    body=copy.body or "",
                    accepted=copy.accepted_at.isoformat(),
                    missing=not (copy.body or "").strip(),
                )
            )
    return ArchiveBoard(owner=account.public_id, texts=texts)
