"""Group membership never grants content. Each preview has its own revocable ticket."""

from base64 import b64decode, b64encode
from hashlib import sha256
from json import loads
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request, Response
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.access import stage
from yangyang.care.models import Artwork
from yangyang.care.scope import confirmed_elders
from yangyang.children.eligibility import independent_adults
from yangyang.children.models import ChildManager, ParentLink
from yangyang.database import Base
from yangyang.identity.api import DB, Current, digest, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import PrivateRecord
from yangyang.identity.schema import Model, Problem

from .admin import members
from .elder_models import ElderInvitation, ElderLink
from .models import Family, Partnership
from .photos import preview, protection

router = APIRouter(
    prefix="/v1/family-groups", responses={s: {"model": Problem} for s in (403, 409, 422)}
)
SIDES = ("我的父母", "伴侣的父母")
ALBUMS = ("宝宝", "婚礼", "旅行")


class FamilyGroup(Base):
    __tablename__ = "family_groups"
    family: Mapped[UUID] = mapped_column(primary_key=True)
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    side: Mapped[str] = mapped_column(primary_key=True)
    revision: Mapped[int]
    readers: Mapped[list] = mapped_column(JSON)
    tickets: Mapped[list] = mapped_column(JSON)


class GroupRequest(Model):
    stop_token: str = ""
    family: UUID
    action: str = ""
    side: str = ""
    revision: int = 0
    reader: str = ""
    source: str = ""
    album: str = ""
    ticket: str = ""


class GroupPerson(Model):
    ref: str
    name: str


class GroupSource(Model):
    ref: str
    label: str
    artwork: bool
    candidates: list[GroupPerson]


class GroupTicket(Model):
    ticket: str
    album: str
    reader: str
    label: str


class RelativeGroup(Model):
    side: str
    revision: int
    people: list[GroupPerson]
    shared: list[GroupTicket]


class GroupBoard(Model):
    stop_token: str = ""
    people: list[GroupPerson]
    groups: list[RelativeGroup]
    sources: list[GroupSource]
    received: list[GroupTicket]


class GroupImage(Model):
    image: str


def scope(body, current, db, response):
    response.headers["Cache-Control"] = "no-store"
    account, _me = lock_self(db, current)
    db.get(Family, body.family, with_for_update=True)
    roster = adult_roster(db, body.family)
    if not current[0].trusted or account.account_id not in roster:
        raise HTTPException(403, "group_denied")
    return account.account_id, roster


def adult_roster(db, family):
    roster = {}
    for m in members(db, family):
        p = db.get(Person, m.person_id)
        if p.account_id and db.get(Account, p.account_id).active and independent_adults(db, p):
            roster[p.account_id] = m.member_ref
    return roster


def photo_contacts(db, family, owner, roster):
    """Only existing adult relationships in this home. Never infer kinship from a group name."""
    persons = {
        p.person_id: p for p in db.scalars(select(Person).where(Person.account_id.in_(roster)))
    }
    me = next(p.person_id for p in persons.values() if p.account_id == owner)
    edges = {}
    roots = {me: "self"}
    for pair in db.scalars(
        select(Partnership).filter_by(
            family_id=family, ended_at=None, first_stopped=None, second_stopped=None
        )
    ):
        if me in (pair.first_id, pair.second_id):
            peer = pair.second_id if me == pair.first_id else pair.first_id
            if peer in persons:
                roots[peer] = edges[peer] = str(pair.invitation_id)
    parents = list(db.scalars(select(ParentLink).filter_by(family_id=family)))
    for link in parents:
        if link.child_id in roots:
            edges[link.parent_id] = f"{roots[link.child_id]}/{link.confirmed_at}"
        if link.parent_id == me:
            edges[link.child_id] = str(link.confirmed_at)
    for elder, inv in db.execute(
        select(ElderLink, ElderInvitation)
        .join(ElderInvitation, ElderLink.invitation_id == ElderInvitation.invitation_id)
        .where(
            ElderLink.family_id == family,
            ElderInvitation.family_id == family,
            ElderInvitation.status == "accepted",
            ElderInvitation.child_id == ElderLink.child_id,
        )
    ):
        if elder.elder_id not in persons or inv.recipient_id != persons[elder.elder_id].account_id:
            continue
        for link in parents:
            if link.parent_id in roots and link.child_id == elder.child_id:
                edges[elder.elder_id] = (
                    f"{roots[link.parent_id]}/{link.confirmed_at}/{inv.invitation_id}"
                )
    people, stamps = {}, {}
    for pid, edge in edges.items():
        if pid not in persons or pid == me:
            continue
        person = persons[pid]
        account = db.get(Account, person.account_id)
        ref = str(roster[person.account_id])
        people[ref] = GroupPerson(ref=ref, name=f"{person.nickname} · {account.public_id}")
        stamps[ref] = [f"{person.account_id}/{edge}"]
    return people, stamps


def catalog(db, family, owner, roster, wanted=None):
    people, sources = {}, {}
    if owner not in roster:
        return people, sources
    people, photos = photo_contacts(db, family, owner, roster)
    rows = db.execute(
        confirmed_elders(owner)
        .where(Family.family_id == family)
        .add_columns(ChildManager.authorization_ref)
    ).all()
    links = {}
    for r in rows:
        if roster.get(r.recipient_id) != r.recipient_ref:
            continue
        ref = str(r.recipient_ref)
        people[ref] = GroupPerson(ref=ref, name=f"{r.recipient_name} · {r.yangyang_id}")
        links.setdefault(ref, []).append(r)
    if not people:
        return people, sources

    def add(row_id, label, data, version, art):
        if not data or not isinstance(data, str):
            return
        try:
            raw = b64decode(data, validate=True)
        except ValueError:
            return
        digest = sha256(raw).hexdigest()
        key = sha256(f"{family}/{roster[owner]}/{row_id}/{version}/{digest}".encode()).hexdigest()
        if wanted is not None and key not in wanted:
            return
        if protection(db, owner, digest):
            return
        stamps = {}
        for ref, options in links.items():
            stamps[ref] = sorted(
                f"{r.invitation_id}/{r.authorization_ref}/{r.recipient_id}"
                for r in options
                if not art or (art.child == r.child_id and art.authorization == r.authorization_ref)
            )
        if not art:
            stamps = photos
        candidates = [people[k] for k, v in stamps.items() if v]
        if candidates:
            sources[key] = (
                GroupSource(ref=key, label=label, artwork=bool(art), candidates=candidates),
                raw,
                stamps,
            )

    for item in db.scalars(
        select(Artwork).filter_by(owner=owner, family=family).with_for_update(read=True)
    ):
        add(item.id, f"{item.artist} · {item.created}", item.original, "art", item)
    for entry in db.scalars(
        select(PrivateRecord).filter_by(owner=owner, kind="diary").with_for_update(read=True)
    ):
        if not entry.payload or entry.video:
            continue
        fields = loads(entry.payload)
        if (
            fields.get("subject") != "自己"
            or fields.get("trashedAt") is not None
            or fields.get("journalFamily") is not None
            or fields.get("kind", "日记") not in ("日记", "时光日记")
            or any(
                fields.get(k)
                for k in ("journal", "memberKey", "journalPeople", "recipients", "video", "date")
            )
        ):
            continue
        add(
            entry.record,
            str(fields.get("time", ""))[:10] + " · 本人照片",
            fields.get("photo"),
            entry.version,
            None,
        )
    return people, sources


def valid(ticket, sources):
    src = sources.get(ticket["source"])
    return src and ticket["stamp"] in src[2].get(ticket["reader"], [])


def received(db, family, actor, roster):
    ref = str(roster[actor])
    for group in db.scalars(select(FamilyGroup).filter_by(family=family)):
        entries = [t for t in group.tickets if t["reader"] == ref]
        if not entries:
            continue
        _, sources = catalog(db, family, group.owner, roster, {t["source"] for t in entries})
        for t in entries:
            if valid(t, sources):
                yield (
                    GroupTicket(ticket=t["ticket"], album=t["album"], reader="", label="亲友分享"),
                    sources[t["source"]][1],
                )


def stop_token(request, db, family, owner):
    from .collaboration import AlbumPair
    from .elder_web import Grant

    groups = sorted(
        (g.side, g.revision)
        for g in db.scalars(select(FamilyGroup).filter_by(family=family, owner=owner))
    )
    links = sorted(
        str(g.link)
        for g in db.scalars(select(Grant).filter_by(family=family, owner=owner, revoked=False))
    )
    rooms = sorted(
        (r.room, r.revision)
        for r in db.scalars(select(AlbumPair).filter_by(family=family))
        if owner in (r.admin, r.guest)
    )
    return digest(request, "stop-sharing", repr((family, owner, groups, links, rooms))).hex()


def stop_sharing(db, family, owner):
    from .collaboration import AlbumPair
    from .elder_web import Grant

    for group in db.scalars(select(FamilyGroup).filter_by(family=family, owner=owner)):
        group.readers = []
        group.tickets = []
        group.revision += 1
    for grant in db.scalars(select(Grant).filter_by(family=family, owner=owner)):
        grant.revoked = True
        grant.session = ""
    for room in db.scalars(select(AlbumPair).filter_by(family=family)):
        if room.admin == owner:
            room.stamp = []
            room.entries = []
        elif room.guest == owner:
            room.entries = [e for e in room.entries if e["admin"]]
        else:
            continue
        room.revision += 1


@router.post("", operation_id="familyGroups")
def board(
    request: Request, body: GroupRequest, current: Current, db: DB, response: Response
) -> GroupBoard:
    owner, roster = scope(body, current, db, response)
    closed = not stage()
    empty = GroupBoard(groups=[], people=[], sources=[], received=[])
    if closed:
        if not body.action:
            empty.stop_token = stop_token(request, db, body.family, owner)
            return empty
        if body.action == "stop_sharing":
            if body.stop_token != stop_token(request, db, body.family, owner):
                raise HTTPException(409, "group_changed")
            stop_sharing(db, body.family, owner)
            db.commit()
            return empty
        if body.action not in ("remove", "withdraw"):
            raise HTTPException(403, "group_denied")
    people, sources = catalog(db, body.family, owner, roster)
    groups = []
    denied = HTTPException(403, "group_denied")
    if body.action and body.side not in SIDES:
        raise denied
    for side in SIDES:
        group = db.get(FamilyGroup, (body.family, owner, side))
        if not group:
            group = FamilyGroup(
                family=body.family, owner=owner, side=side, revision=0, readers=[], tickets=[]
            )
        if body.action and body.side == side:
            if body.revision != group.revision:
                raise HTTPException(409, "group_changed")
            ref = body.reader
            if body.action == "join" and ref in people and ref not in group.readers:
                group.readers = [*group.readers, ref]
            elif body.action == "remove" and ref in group.readers:
                group.readers = [r for r in group.readers if r != ref]
                group.tickets = [t for t in group.tickets if t["reader"] != ref]
            elif body.action == "withdraw" and any(
                t["ticket"] == body.ticket for t in group.tickets
            ):
                group.tickets = [t for t in group.tickets if t["ticket"] != body.ticket]
            elif body.action == "publish" and ref in group.readers and body.source in sources:
                src, _, stamps = sources[body.source]
                if not stamps.get(ref) or body.album not in (
                    ("孩子作品",) if src.artwork else ALBUMS
                ):
                    raise denied
                group.tickets = [
                    t
                    for t in group.tickets
                    if (t["reader"], t["source"], t["album"]) != (ref, body.source, body.album)
                ]
                group.tickets = [
                    *group.tickets,
                    {
                        "ticket": str(uuid4()),
                        "reader": ref,
                        "source": body.source,
                        "album": body.album,
                        "stamp": stamps[ref][0],
                    },
                ]
            else:
                raise denied
            group.revision += 1
            db.add(group)
        groups.append(
            RelativeGroup(
                side=side,
                revision=group.revision,
                people=[
                    people.get(r, GroupPerson(ref=r, name="资格已失效")) for r in group.readers
                ],
                shared=[
                    GroupTicket(
                        ticket=t["ticket"],
                        album=t["album"],
                        reader=t["reader"],
                        label=sources[t["source"]][0].label if valid(t, sources) else "来源已失效",
                    )
                    for t in group.tickets
                ],
            )
        )
    result = GroupBoard(
        groups=groups,
        people=list(people.values()),
        sources=[v[0] for v in sources.values()],
        received=[item for item, _ in received(db, body.family, owner, roster)],
    )
    db.commit()
    return empty if closed else result


@router.post("/image", operation_id="familyGroupImage")
def image(body: GroupRequest, current: Current, db: DB, response: Response) -> GroupImage:
    owner, roster = scope(body, current, db, response)
    if not stage():
        raise HTTPException(403, "group_denied")
    if body.source and not body.ticket:
        _, sources = catalog(db, body.family, owner, roster, {body.source})
        if body.source in sources:
            return GroupImage(image=b64encode(preview(sources[body.source][1])).decode())
    elif body.ticket and not body.source:
        for item, raw in received(db, body.family, owner, roster):
            if item.ticket == body.ticket:
                return GroupImage(image=b64encode(preview(raw)).decode())
    raise HTTPException(403, "group_denied")
