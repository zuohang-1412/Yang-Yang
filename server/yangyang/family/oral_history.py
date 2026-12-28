"""One invitation and one immutable speaker contribution per clip."""

import base64
import hmac
import json
import os
import struct
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
from sqlalchemy import func, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.eligibility import independent_adults
from yangyang.database import Base
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .gift_api import locked_roster


class OralHistory(Base):
    __tablename__ = "oral_history"
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID] = mapped_column(primary_key=True)
    speaker: Mapped[UUID]
    editor: Mapped[UUID]
    owner: Mapped[UUID]
    organizer: Mapped[UUID]
    state: Mapped[str]
    revision: Mapped[int]
    transfer: Mapped[bool]
    museum: Mapped[bool]
    payload: Mapped[bytes]


class OralChoice(Model):
    ref: UUID


class OralRequest(Model):
    family: UUID
    action: Literal[
        "list",
        "invite",
        "reject",
        "cancel",
        "save",
        "delete",
        "allow",
        "deny",
        "museum",
        "hide",
        "preview",
        "play",
    ]
    ref: str = ""
    recipient: str = ""
    transcript: str = ""
    audio: str = ""
    solo: bool = False
    revision: int = 0
    selection: list[OralChoice] = []  # noqa: RUF012 - Pydantic copies the OpenAPI default


class OralPeer(Model):
    ref: UUID
    name: str


class OralClip(Model):
    ref: UUID
    speaker: str
    editor: str
    mine: bool
    pending: bool
    revision: int
    transfer: bool
    museum: bool
    recorded: str
    transcript: str
    audio: str


class OralBoard(Model):
    peers: list[OralPeer]
    items: list[OralClip]


def require(ok):
    if not ok:
        raise HTTPException(409, "oral_history_changed")


def validate_audio(value):
    # Accept only a single PCM data chunk. No LIST, tags, filenames or trailing data.
    require(len(value) <= 1280060)
    try:
        raw = base64.b64decode(value, validate=True)
    except ValueError:
        require(False)
    n = len(raw) - 44
    require(0 < n <= 960000 and n % 2 == 0)
    require(
        raw[:44]
        == struct.pack(
            "<4sI8sIHHIIHH4sI",
            b"RIFF",
            n + 36,
            b"WAVEfmt ",
            16,
            1,
            1,
            16000,
            32000,
            2,
            16,
            b"data",
            n,
        )
    )
    return base64.b64encode(raw).decode()


@router.post("/oral-history", operation_id="oralHistory")
def oral_history(
    body: OralRequest, current: Current, db: DB, request: Request, response: Response
) -> OralBoard:
    check_device(current, response)
    family = body.family
    _, members, me = locked_roster(db, family, current)
    actor = me.member_ref
    people = {}
    names = {}
    for key, m in sorted(members.items()):
        p = db.get(Person, m.person_id, with_for_update={"read": True})
        names[key] = p.nickname
        if p.account_id and independent_adults(db, p):
            a = db.get(Account, p.account_id)
            if a.active and a.password_hash:
                people[key] = (a.account_id, p.nickname, a.public_id)
    require(actor in people)
    cipher = AESGCM(hmac.digest(request.app.state.key, b"oral-history-v1", "sha256"))

    def aad(r):
        return b"".join(v.bytes for v in (family, r.ref, r.speaker, r.editor, r.owner, r.organizer))

    def read(r):
        return json.loads(cipher.decrypt(r.payload[:12], r.payload[12:], aad(r)))

    def check_credit(r, data):
        # The speaker confirms the audio. Independently stop known third-party
        # credits or account identifiers appearing in the readable attachment.
        import re
        from unicodedata import normalize

        def compact(value):
            return "".join(normalize("NFKC", value).casefold().split())

        for field in ("speaker", "editor", "transcript"):
            line = compact(data[field])
            require(not re.search(r"yy[0-9]{6,}", line))
            require(
                not any(
                    compact(name) and compact(name) in line
                    for key, name in names.items()
                    if key not in (r.editor, r.speaker)
                )
            )

    def valid(r):
        return (
            r.speaker in people
            and r.editor in people
            and people[r.speaker][0] == r.owner
            and people[r.editor][0] == r.organizer
            and actor in (r.editor, r.speaker)
        )

    op = body.action
    if op not in ("list", "preview"):
        try:
            ref = UUID(body.ref)
            if op == "invite":
                peer = UUID(body.recipient)
        except ValueError:
            raise HTTPException(409, "oral_history_changed") from None
        r = db.get(OralHistory, (ref, family), with_for_update=True)
        if op == "invite":
            require(peer in people and people[peer][0] != people[actor][0])
            if r:
                require(
                    valid(r) and r.state == "pending" and r.editor == actor and r.speaker == peer
                )
            else:
                db.add(
                    OralHistory(
                        ref=ref,
                        family=family,
                        speaker=peer,
                        editor=actor,
                        owner=people[peer][0],
                        organizer=people[actor][0],
                        state="pending",
                        revision=0,
                        transfer=False,
                        museum=False,
                        payload=b"",
                    )
                )
        else:
            require(r and valid(r))
            if op in ("delete", "reject", "cancel"):
                require(
                    (op == "delete" and r.speaker == actor and r.state == "saved")
                    or (op == "reject" and r.speaker == actor and r.state == "pending")
                    or (op == "cancel" and r.editor == actor and r.state == "pending")
                )
                r.state = "closed"
                r.payload = b""
                r.transfer = r.museum = False
            elif op == "save":
                require(
                    actor == r.speaker and body.solo and 0 < len(body.transcript.strip()) <= 800
                )
                data = {"audio": validate_audio(body.audio), "transcript": body.transcript.strip()}
                if r.state == "saved":
                    old = read(r)
                    require(all(old[k] == v for k, v in data.items()))
                else:
                    require(r.state == "pending")
                    data.update(
                        speaker=people[actor][1],
                        editor=people[r.editor][1],
                        recorded=db.scalar(select(func.clock_timestamp())).isoformat(),
                    )
                    check_credit(r, data)
                    nonce = os.urandom(12)
                    r.payload = nonce + cipher.encrypt(nonce, json.dumps(data).encode(), aad(r))
                    r.state = "saved"
            elif op == "play":
                require(r.state == "saved")
            else:
                require(actor == r.speaker and r.state == "saved" and body.revision == r.revision)
                if op in ("allow", "deny"):
                    r.transfer = op == "allow"
                else:
                    r.museum = op == "museum"
                r.revision += 1
    db.flush()
    rows = {
        r.ref: r
        for r in db.scalars(
            select(OralHistory)
            .filter_by(family=family)
            .where(
                OralHistory.state != "closed",
                (OralHistory.editor == actor) | (OralHistory.speaker == actor),
            )
            .order_by(OralHistory.ref)
        )
        if valid(r)
    }
    if op == "preview":
        selection = [item.ref for item in body.selection]
        require(0 < len(selection) <= 5 and len(set(selection)) == len(selection))
        require(all(k in rows and rows[k].editor == actor and rows[k].transfer for k in selection))
        rows = {k: rows[k] for k in selection}
    if op == "play":
        rows = {ref: rows[ref]}
    items = []
    for r in rows.values():
        pending = r.state == "pending"
        data = (
            {
                "speaker": people[r.speaker][1],
                "editor": people[r.editor][1],
                "recorded": "",
                "transcript": "",
                "audio": "",
            }
            if pending
            else read(r)
        )
        if op == "preview":
            check_credit(r, data)
        if op not in ("preview", "play"):
            data["audio"] = ""
        items.append(
            OralClip(
                ref=r.ref,
                mine=r.speaker == actor,
                pending=pending,
                revision=r.revision,
                transfer=r.transfer,
                museum=r.museum,
                **data,
            )
        )
    peers = (
        []
        if op in ("preview", "play")
        else [OralPeer(ref=k, name=f"{p[1]} · {p[2]}") for k, p in people.items() if k != actor]
    )
    db.commit()
    return OralBoard(peers=peers, items=items)
