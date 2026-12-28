import base64
import hmac
import json
import os
from datetime import date
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.eligibility import independent_adults
from yangyang.children.models import ParentLink
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .elder_models import ElderLink
from .gift_api import locked_roster
from .legacy_review import ReviewCase, enabled
from .models import Partnership
from .museum_sources import sources
from .photos import preview
from .review_desk import snapshot_for


class Original(Base):
    __tablename__ = "museum_original"
    family: Mapped[UUID] = mapped_column(primary_key=True)
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    author: Mapped[UUID]
    owner: Mapped[UUID]
    payload: Mapped[bytes]
    grants: Mapped[dict] = mapped_column(JSON)
    revision: Mapped[int]


class MuseumRequest(Model):
    family: UUID
    action: Literal[
        "memorial",
        "visit",
        "dedicate",
        "undedicate",
        "clear_memorial",
        "list",
        "manage",
        "create",
        "link",
        "share",
        "display",
        "include",
        "remove",
        "hide",
        "revoke",
        "delete",
        "detail",
        "inbox",
        "read",
        "original",
    ]
    source: str = ""
    ref: str = ""
    version: int = 0
    peer: str = ""
    expected: str = ""
    title: str = Field(default="", max_length=60)
    day: str = ""
    story: str = Field(default="", max_length=2000)
    restoration: str = Field(default="", max_length=1000)
    photo: str = Field(default="", max_length=5592408)


class MuseumPeer(Model):
    ref: str
    name: str
    state: str
    memorial: bool = False


class MuseumItem(Model):
    contents: str = ""
    private_letter: bool = False
    unavailable: bool = False
    has_memorial: bool = False
    ref: str
    version: int
    path: str
    title: str
    day: str
    event: bool
    grants: list[MuseumPeer]


class MuseumSource(Model):
    ref: str
    title: str


class MuseumBoard(Model):
    sources: list[MuseumSource] = Field(default=[])
    audio: str = ""
    items: list[MuseumItem]
    peers: list[MuseumPeer]
    story: str
    photo: str
    original: str = ""
    restoration: str = ""
    credit: str = ""


def require(ok):
    if not ok:
        raise HTTPException(409, "museum_changed")


def relation(db, family, viewer, author):
    for child, parent, reverse in [(viewer, author, False), (author, viewer, True)]:
        link = db.get(ParentLink, (family, child, parent))
        if link:
            return [
                "孩子" if reverse else {"mother": "妈妈", "father": "爸爸"}[link.role],
                link.confirmed_at.isoformat(),
            ]
        if elder := db.get(ElderLink, (family, child, parent)):
            return ["孙辈" if reverse else "祖辈", str(elder.invitation_id)]
    pair = db.get(Partnership, tuple(sorted((viewer, author))), with_for_update={"read": True})
    if (
        pair
        and pair.family_id == family
        and not (pair.first_stopped or pair.second_stopped or pair.ended_at)
    ):
        return ["伴侣", str(pair.invitation_id)]
    return ""


@router.post("/museum", operation_id="museum")
def museum(
    body: MuseumRequest, current: Current, db: DB, request: Request, response: Response
) -> MuseumBoard:
    check_device(current, response)
    family = body.family
    home, members, me = locked_roster(db, family, current)
    actor = me.member_ref
    people = {}
    for k, m in sorted(members.items()):
        p = db.get(Person, m.person_id, with_for_update={"read": True}, populate_existing=True)
        if p.account_id and independent_adults(db, p):
            a = db.get(Account, p.account_id)
            if a.active and a.password_hash:
                people[k] = (str(a.account_id), f"{p.nickname} · {a.public_id}")
    require(actor in people)
    owner = current[1].account_id
    cipher = AESGCM(hmac.digest(request.app.state.key, b"museum-v1", "sha256"))

    def aad(r):
        return family.bytes + r.ref.bytes + r.author.bytes + r.owner.bytes

    def path(viewer, author):
        return relation(db, family, members[viewer].person_id, members[author].person_id)

    def grant(r, k, prefix=""):
        g = r.grants.get(prefix + str(k))
        if (
            g
            and k in people
            and g[0] == people[k][0]
            and g[1] == path(k, r.author)
            and g[3] == people[k][1]
        ):
            return g[2]
        return ""

    def ticket(k):
        raw = json.dumps([str(family), str(actor), str(k), people[k], path(k, actor)]).encode()
        return hmac.digest(request.app.state.key, b"museum-peer:" + raw, "sha256").hex()

    def peers(r=None):
        return [
            MuseumPeer(
                ref=ticket(k),
                name=v[1],
                state=grant(r, k) if r else "",
                memorial=bool(r and grant(r, k, "memorial:")),
            )
            for k, v in people.items()
            if k != actor and path(k, actor)
        ]

    cache = {}

    def available(author):
        if author not in cache:
            cache[author] = sources(
                db, request.app.state.key, (home, members, members[author]), people
            )
        return cache[author]

    op = body.action
    memorial = op in ("memorial", "visit")
    if memorial or op in ("dedicate", "undedicate", "clear_memorial"):
        enabled()
    verified = {}

    def reviewed(row):
        if row.author not in verified:
            verified[row.author] = {}
            case = db.scalar(
                select(ReviewCase).filter_by(
                    family=family,
                    subject=row.author,
                    owner=row.owner,
                    applicant=actor,
                    account=owner,
                    category="",
                )
            )
            if case and case.history[-1].get("resolved"):
                try:
                    snapshot = snapshot_for(db, case.ref, claiming=True)
                except HTTPException:
                    return False
                if not snapshot["held"] and snapshot["stamp"] == case.history[-1]["stamp"]:
                    verified[row.author] = case.history[-1].get("memorial", {})
        review = verified[row.author].get(str(row.ref), {})
        return review.get("deathVerified") is True and review.get("version") == row.revision

    detail = op in ("detail", "read", "original", "visit")
    manage = not memorial and op not in ("list", "detail", "inbox", "read")
    if op not in ("list", "manage", "inbox", "memorial"):
        try:
            ref = UUID(body.ref)
        except ValueError:
            require(False)
        r = db.get(Original, (family, ref))
        if op == "link":
            require(not r and body.source in available(actor))
            r = Original(family=family, ref=ref, author=actor, owner=owner, grants={}, revision=1)
            nonce = os.urandom(12)
            raw = json.dumps({"source": body.source}).encode()
            r.payload = nonce + cipher.encrypt(nonce, raw, aad(r))
            db.add(r)
        elif op == "create":
            require(not r and body.title.strip() and body.story.strip())
            try:
                day = date.fromisoformat(body.day)
                photo = (
                    base64.b64encode(preview(base64.b64decode(body.photo, validate=True))).decode()
                    if body.photo
                    else ""
                )
            except ValueError:
                require(False)
            require(day <= date.today() and (photo or not body.restoration.strip()))
            r = Original(family=family, ref=ref, author=actor, owner=owner, grants={}, revision=1)
            nonce = os.urandom(12)
            raw = json.dumps(
                {
                    "day": day.isoformat(),
                    "title": body.title.strip(),
                    "story": body.story.strip(),
                    "photo": photo,
                    "original": body.photo,
                    "restoration": body.restoration.strip(),
                    "credit": people[actor][1],
                }
            ).encode()
            r.payload = nonce + cipher.encrypt(nonce, raw, aad(r))
            db.add(r)
        elif not detail:
            require(
                r
                and r.payload
                and r.author == actor
                and r.owner == owner
                and r.revision == body.version
            )
            if op == "clear_memorial":
                r.grants = {k: v for k, v in r.grants.items() if not k.startswith("memorial:")}
            elif op == "delete":
                r.payload = b""
                r.grants = {}
            else:
                payload = json.loads(cipher.decrypt(r.payload[:12], r.payload[12:], aad(r)))
                if "source" in payload and op not in ("undedicate", "revoke", "hide", "remove"):
                    require(payload["source"] in available(actor))
                    if op == "dedicate":
                        require(not available(actor)[payload["source"]].get("private_letter"))
                peer = next((k for k in people if k != actor and ticket(k) == body.peer), None)
                require(peer and people[peer][1] == body.expected and path(peer, actor))
                prefix = "memorial:" if op in ("dedicate", "undedicate") else ""
                state = grant(r, peer, prefix)
                transitions = {
                    "dedicate": ([""], "dedicated"),
                    "undedicate": (["dedicated"], ""),
                    "share": ([""], "shared"),
                    "display": (["shared"], "shown"),
                    "include": (["shown"], "event"),
                    "remove": (["event"], "shown"),
                    "hide": (["shown", "event"], "shared"),
                    "revoke": (["shared", "shown", "event"], ""),
                }
                allowed, new = transitions[op]
                require(state in allowed)
                grants = dict(r.grants)
                if new:
                    grants[prefix + str(peer)] = [
                        people[peer][0],
                        path(peer, actor),
                        new,
                        body.expected,
                    ]
                else:
                    grants.pop(prefix + str(peer))
                r.grants = grants
            r.revision += 1
        db.flush()
    board = MuseumBoard(items=[], peers=peers() if manage else [], story="", photo="")
    if manage and not detail:
        board.sources = [
            MuseumSource(ref=k, title=v["day"] + " · " + v["title"])
            for k, v in available(actor).items()
        ]
    q = select(Original).filter_by(family=family)
    if detail:
        q = q.filter_by(ref=ref, revision=body.version)
    for row in db.scalars(q):
        if not row.payload or row.author not in people or people[row.author][0] != str(row.owner):
            continue
        mine = row.author == actor
        if manage != mine:
            continue
        state = "" if mine else grant(row, actor, "memorial:" if memorial else "")
        if not mine and (not state or (op in ("detail", "list") and state == "shared")):
            continue
        if memorial and not reviewed(row):
            continue
        data = json.loads(cipher.decrypt(row.payload[:12], row.payload[12:], aad(row)))
        has_memorial = mine and any(k.startswith("memorial:") for k in row.grants)
        linked = "source" in data
        if linked:
            data = available(row.author).get(data["source"])
            if not data:
                if has_memorial and not detail:
                    board.items.append(
                        MuseumItem(
                            ref=str(row.ref),
                            version=row.revision,
                            path="本人",
                            title="来源已失效",
                            day="",
                            event=False,
                            grants=peers(row),
                            unavailable=True,
                            has_memorial=True,
                        )
                    )
                continue
        contents = "故事全文"
        if data.get("audio"):
            contents = "原声、文字、讲述人和整理人署名"
        elif linked:
            contents = "作品全文" if data["title"].startswith("人生档案库") else "信件全文"
        elif data["photo"]:
            contents += "、照片预览"
            if data.get("restoration"):
                contents += "、修复记录"
        board.items.append(
            MuseumItem(
                ref=str(row.ref),
                version=row.revision,
                path="本人" if mine else path(actor, row.author)[0] + " · " + people[row.author][1],
                title=data["title"],
                contents=contents,
                private_letter=data.get("private_letter", False),
                has_memorial=has_memorial,
                day=data["day"],
                event=state == "event",
                grants=peers(row) if mine else [],
            )
        )
        if detail:
            board.audio = data.get("audio", "")
            board.story = data["story"]
            board.photo = data["photo"]
            board.credit = data.get("credit", people[row.author][1])
            board.restoration = data.get("restoration", "")
            if mine:
                board.original = data.get("original", "")
    require(not detail or board.items)
    board.items.sort(key=lambda x: (x.day, x.ref))
    db.commit()
    return board


def review_memorial(db, secret, case_ref, stamp, ref, version, *, death_verified):
    """Offline fictional desk only. Never changes the copy decision or its revision."""
    from .review_desk import authorize

    operator = authorize(secret)
    snapshot = snapshot_for(db, case_ref, claiming=True)
    case = db.get(ReviewCase, case_ref)
    last = case.history[-1]
    require(not case.category and last.get("resolved") and not snapshot["held"])
    require(stamp == snapshot["stamp"] == last["stamp"])
    row = db.get(Original, (case.family, ref), with_for_update=True)
    require(row and row.payload and row.author == case.subject and row.owner == case.owner)
    grant = row.grants.get(f"memorial:{case.applicant}")
    require(grant and grant[0] == str(case.account) and row.revision == version)
    require(type(death_verified) is bool)
    records = last.get("memorial", {})
    record = {"version": version, "deathVerified": death_verified, "operator": operator}
    case.history = [*case.history[:-1], {**last, "memorial": {**records, str(ref): record}}]
    db.commit()
