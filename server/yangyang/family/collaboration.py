"""Private two-person albums. References never confer access to originals."""

from base64 import b64encode
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.access import stage
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

from .family_groups import ALBUMS, GroupPerson, catalog, photo_contacts, scope
from .photos import preview

router = APIRouter()
BITS = {"upload": 1, "download": 2, "like": 4, "comment": 8}


class AlbumPair(Base):
    __tablename__ = "album_pairs"
    room: Mapped[str] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    album: Mapped[str]
    admin: Mapped[UUID]
    guest: Mapped[UUID]
    stamp: Mapped[list] = mapped_column(JSON)
    rights: Mapped[int]
    revision: Mapped[int]
    entries: Mapped[list] = mapped_column(JSON)


class AlbumAction(Model):
    family: UUID
    album: str
    room: str = ""
    reader: str = ""
    action: str = ""
    source: str = ""
    entry: str = ""
    position: int = Field(0, ge=0)
    message: str = Field("", max_length=160)
    rights: int = Field(0, ge=0, le=15, strict=True)
    revision: int = 0


class AlbumNote(Model):
    text: str


class AlbumEntry(Model):
    entry: str
    mine: bool
    liked: bool
    likes: int
    comments: list[AlbumNote]


class AlbumRoom(Model):
    room: str
    revision: int
    reader: str
    admin: bool
    rights: int
    entries: list[AlbumEntry]


class AlbumBoard(Model):
    people: list[GroupPerson]
    sources: list[GroupPerson]
    rooms: list[AlbumRoom]
    image: str


def require(condition):
    if not condition:
        raise HTTPException(403, "album_denied")


@router.post(
    "/v1/collaboration",
    operation_id="collaboration",
    responses={s: {"model": Problem} for s in (403, 409, 422)},
)
def collaboration(body: AlbumAction, current: Current, db: DB, response: Response) -> AlbumBoard:
    actor, roster = scope(body, current, db, response)
    closed = not stage()
    require(not closed or body.action in ("close", "withdraw", "remove", "remove_comment"))
    require(body.album in ALBUMS)
    people, _ = photo_contacts(db, body.family, actor, roster)
    refs = {str(r): a for a, r in roster.items()}

    def stamp(admin, guest):
        if admin not in roster or guest not in roster:
            return []
        x, y = str(roster[admin]), str(roster[guest])
        _, edges = photo_contacts(db, body.family, admin, roster)
        _, back = photo_contacts(db, body.family, guest, roster)
        if y in edges and x in back:
            return [x, y, edges[y], back[x]]
        return []

    people = {ref: p for ref, p in people.items() if stamp(actor, refs[ref])}
    cache = {}

    def photos(author):
        if author not in cache:
            _, sources = catalog(db, body.family, author, roster)
            cache[author] = {k: v for k, v in sources.items() if not v[0].artwork}
        return cache[author]

    rooms = {
        r.room: r
        for r in db.scalars(
            select(AlbumPair)
            .filter_by(family=body.family, album=body.album)
            .where((AlbumPair.admin == actor) | (AlbumPair.guest == actor))
            .with_for_update()
        )
        if r.stamp and r.stamp == stamp(r.admin, r.guest)
    }
    image = ""
    action = body.action
    if action == "grant" and not body.room:
        require(body.reader in people)
        guest = refs[body.reader]
        edge = stamp(actor, guest)
        require(edge)
        if any(r.admin == actor and r.guest == guest for r in rooms.values()):
            raise HTTPException(409, "refresh")
        r = AlbumPair(
            room=str(uuid4()),
            family=body.family,
            album=body.album,
            admin=actor,
            guest=guest,
            stamp=edge,
            rights=body.rights,
            revision=1,
            entries=[],
        )
        rooms[r.room] = r
        db.add(r)
    elif action:
        require(body.room in rooms)
        r = rooms[body.room]
        admin = actor == r.admin
        require(admin or action in ("view", "withdraw") or (BITS.get(action, 0) & r.rights))
        if body.revision != r.revision:
            raise HTTPException(409, "refresh")
        if action == "grant":
            require(body.reader == str(roster[r.guest]))
            r.rights = body.rights
        elif action == "close":
            r.stamp = []
            r.entries = []
            del rooms[r.room]
        elif action == "upload":
            require(body.source in photos(actor))
            if not any(e["source"] == body.source for e in r.entries):
                r.entries = [
                    *r.entries,
                    {
                        "entry": str(uuid4()),
                        "source": body.source,
                        "admin": admin,
                        "likes": [],
                        "comments": [],
                    },
                ]
        else:
            e = next((e for e in r.entries if e["entry"] == body.entry), None)
            require(e)
            author = r.admin if e["admin"] else r.guest
            src = photos(author).get(e["source"])
            require(src)
            if action in ("view", "download"):
                image = b64encode(preview(src[1])).decode()
            elif action in ("remove", "withdraw"):
                require(action == "remove" or actor == author)
                r.entries = [v for v in r.entries if v != e]
            else:
                updated = dict(e)
                if action == "like":
                    updated["likes"] = list(set(e["likes"]) ^ {admin})
                elif action == "remove_comment":
                    require(admin and body.position < len(e["comments"]))
                    updated["comments"] = [
                        c for i, c in enumerate(e["comments"]) if i != body.position
                    ]
                elif action == "comment":
                    require(body.message.strip() and len(e["comments"]) < 100)
                    updated["comments"] = [*e["comments"], [admin, body.message.strip()]]
                else:
                    raise HTTPException(403, "album_denied")
                r.entries = [updated if v == e else v for v in r.entries]
        if action not in ("view", "download"):
            r.revision += 1
    if closed:
        db.commit()
        return AlbumBoard(people=[], sources=[], rooms=[], image="")
    result = []
    for r in rooms.values():
        admin = r.admin == actor
        entries = []
        for e in r.entries:
            if e["source"] not in photos(r.admin if e["admin"] else r.guest):
                continue
            entries.append(
                AlbumEntry(
                    entry=e["entry"],
                    mine=e["admin"] == admin,
                    liked=admin in e["likes"],
                    likes=len(e["likes"]),
                    comments=[
                        AlbumNote(text=("我 · " if who == admin else "对方 · ") + msg)
                        for who, msg in e["comments"]
                    ],
                )
            )
        result.append(
            AlbumRoom(
                room=r.room,
                revision=r.revision,
                reader=str(roster[r.guest if admin else r.admin]),
                admin=admin,
                rights=r.rights,
                entries=entries,
            )
        )
    board = AlbumBoard(
        people=list(people.values()),
        sources=[GroupPerson(ref=k, name=v[0].label) for k, v in photos(actor).items()],
        rooms=result,
        image=image,
    )
    db.commit()
    return board
