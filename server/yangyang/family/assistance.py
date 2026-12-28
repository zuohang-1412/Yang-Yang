"""Single-appointment invitations. No record, reminder or account capability."""

import hmac
import os
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
from sqlalchemy import func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.eligibility import independent_adults
from yangyang.children.models import ParentLink
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .gift_api import locked_roster


class Assistance(Base):
    __tablename__ = "parent_assistance"
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID] = mapped_column(primary_key=True)
    parent: Mapped[UUID]
    child: Mapped[UUID]
    owner: Mapped[UUID]
    helper: Mapped[UUID]
    state: Mapped[str]
    payload: Mapped[bytes]


class AssistanceRequest(Model):
    family: UUID
    action: Literal["list", "invite", "accept", "reject", "withdraw", "stop"]
    ref: str = ""
    recipient: str = ""
    kind: Literal["", "复诊", "采购", "陪伴"] = ""
    place: Literal["", "门诊大厅", "超市入口", "小区门口", "公园正门", "家中"] = ""
    start: int = 0
    end: int = 0


class Helper(Model):
    ref: UUID
    name: str


class Arrangement(Model):
    ref: UUID
    name: str
    outgoing: bool
    state: str
    kind: str
    place: str
    start: int
    end: int


class AssistanceBoard(Model):
    now: int
    children: list[Helper]
    items: list[Arrangement]


def require(ok):
    if not ok:
        raise HTTPException(409, "assistance_changed")


@router.post("/parent-assistance", operation_id="parentAssistance")
def assistance(
    body: AssistanceRequest, current: Current, db: DB, request: Request, response: Response
) -> AssistanceBoard:
    check_device(current, response)
    family = body.family
    _, members, me = locked_roster(db, family, current)
    actor = me.member_ref
    refs = {m.person_id: r for r, m in members.items()}
    pairs = {}
    children = []
    destinations = {}
    for link in db.scalars(select(ParentLink).filter_by(family_id=family).with_for_update()):
        if me.person_id not in (link.parent_id, link.child_id):
            continue
        parent, child = refs.get(link.parent_id), refs.get(link.child_id)
        if not parent or not child:
            continue
        a, b = [
            db.get(Person, p, with_for_update={"read": True})
            for p in (link.parent_id, link.child_id)
        ]
        if not b.account_id or not a.account_id or not independent_adults(db, a, b):
            continue
        x, y = [db.get(Account, p.account_id) for p in (a, b)]
        if not (x.active and y.active and x.password_hash and y.password_hash):
            continue
        other = b if actor == parent else a
        name = other.nickname + " · " + (y if actor == parent else x).public_id
        pairs[parent, child] = (a.account_id, b.account_id, name)
        if actor == parent:
            # Bind a preview to both accounts and the displayed identity.
            binding = b"".join(v.bytes for v in (family, parent, child, a.account_id, b.account_id))
            digest = hmac.digest(
                request.app.state.key, b"assistance-target:" + binding + name.encode(), "sha256"
            )
            token = UUID(bytes=digest[:16])
            destinations[token] = child
            children.append(Helper(ref=token, name=name))

    cipher = AESGCM(hmac.digest(request.app.state.key, b"parent-assistance-v1", "sha256"))

    def aad(row):
        return b"".join(
            v.bytes for v in (family, row.ref, row.parent, row.child, row.owner, row.helper)
        )

    def read(row):
        return AssistanceRequest.model_validate_json(
            cipher.decrypt(row.payload[:12], row.payload[12:], aad(row))
        )

    def valid(row):
        return pairs.get((row.parent, row.child), ())[:2] == (row.owner, row.helper)

    now = int(db.scalar(select(func.clock_timestamp())).timestamp())
    if body.action != "list":
        try:
            ref = UUID(body.ref)
            if body.action == "invite":
                recipient = destinations.get(UUID(body.recipient))
        except ValueError:
            raise HTTPException(409, "assistance_changed") from None
        row = db.get(Assistance, (ref, family))
        if body.action == "invite":
            require((actor, recipient) in pairs and body.kind and body.place)
            require(
                now - 300 <= body.start <= now + 366 * 86400
                and now < body.end <= body.start + 86400
                and body.end > body.start
            )
            if row:
                require(
                    row.parent == actor
                    and valid(row)
                    and read(row) == body
                    and row.state in ("pending", "accepted")
                )
            else:
                owner, helper, _ = pairs[actor, recipient]
                row = Assistance(
                    ref=ref,
                    family=family,
                    parent=actor,
                    child=recipient,
                    owner=owner,
                    helper=helper,
                    state="pending",
                )
                nonce = os.urandom(12)
                row.payload = nonce + cipher.encrypt(
                    nonce, body.model_dump_json().encode(), aad(row)
                )
                db.add(row)
        else:
            require(row and actor in (row.parent, row.child))
            target = {
                "accept": "accepted",
                "reject": "rejected",
                "withdraw": "withdrawn",
                "stop": "stopped",
            }[body.action]
            require(
                body.action == "stop"
                or actor == (row.parent if body.action == "withdraw" else row.child)
            )
            # A replay is still an authorization check, including after expiry.
            require((row.owner if actor == row.parent else row.helper) == current[1].account_id)
            if body.action == "accept":
                require(valid(row) and read(row).end > now)
            if row.state != target:
                require(row.state == ("accepted" if body.action == "stop" else "pending"))
                row.state = target
    db.flush()
    items = []
    for row in db.scalars(
        select(Assistance).where(
            Assistance.family == family,
            Assistance.state.in_(["pending", "accepted"]),
            (Assistance.parent == actor) | (Assistance.child == actor),
        )
    ):
        if not valid(row):
            continue
        plan = read(row)
        if plan.end <= now:
            continue
        items.append(
            Arrangement(
                ref=row.ref,
                name=pairs[row.parent, row.child][2],
                outgoing=actor == row.parent,
                state=row.state,
                kind=plan.kind,
                place=plan.place,
                start=plan.start,
                end=plan.end,
            )
        )
    db.commit()
    return AssistanceBoard(
        now=now, children=children, items=sorted(items, key=lambda item: item.start)
    )
