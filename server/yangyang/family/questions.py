import hmac
import json
import os
from datetime import UTC, date, datetime, timedelta, timezone
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import delete, select, update

from yangyang.children.eligibility import independent_adults
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import PrivateRecord
from yangyang.identity.schema import Model, Problem

from .models import (
    Appointment,
    CheckIn,
    CheckInAudit,
    CoupleNote,
    CoupleWish,
    DailyChoice,
    Family,
    Invitation,
    Membership,
    MonthlyEvent,
    Partnership,
    QuestionAccess,
    Seedling,
)
from .photos import PhotoScope

router = APIRouter(
    prefix="/v1/questions", responses={n: {"model": Problem} for n in (401, 403, 409, 422)}
)
PROMPTS = (
    "今天有什么小事让你笑了？",
    "下次散步，你想和我去哪儿？",
    "最近哪一刻，你觉得被理解了？",
    "如果明天多出一小时，你想怎么过？",
    "今天想和我分享哪一种味道？",
    "最近有什么事想让我搭把手？",
    "下个周末，你想一起试试什么？",
)


def today():
    return datetime.now(timezone(timedelta(hours=8))).date().isoformat()


class QuestionBoard(Model):
    day: str
    relation: UUID
    prompt: str
    mine: str
    peer: str
    skipped: bool


class QuestionChoice(PhotoScope):
    relation: UUID
    day: str
    action: Literal["answer", "skip"]
    answer: str = Field(max_length=300)


def context(body, current, db):
    account, me = lock_self(db, current)
    denied = HTTPException(403, "partner_unavailable")
    # Serialize with partner withdrawal and the other participant's choice.
    db.get(Family, body.family, with_for_update=True)
    actor = db.get(Membership, (body.family, me.person_id))
    if not current[0].trusted or not actor or actor.member_ref != body.member:
        raise denied
    pair = db.scalar(
        select(Partnership).where(
            Partnership.family_id == body.family,
            (Partnership.first_id == me.person_id) | (Partnership.second_id == me.person_id),
            Partnership.ended_at.is_(None),
            Partnership.first_stopped.is_(None),
            Partnership.second_stopped.is_(None),
        )
    )
    if not pair:
        raise denied
    peer_id = pair.second_id if pair.first_id == me.person_id else pair.first_id
    peer = db.get(Person, peer_id)
    partner = db.get(Membership, (body.family, peer_id))
    invite = db.get(Invitation, pair.invitation_id)
    if (
        not partner
        or not peer.account_id
        or not db.get(Account, peer.account_id).active
        or invite.status != "accepted"
        or {invite.sender_id, invite.recipient_id} != {account.account_id, peer.account_id}
        or not independent_adults(db, me, peer)
    ):
        raise denied
    day = today()
    relation = pair.invitation_id
    db.execute(delete(DailyChoice).where(DailyChoice.relation == relation, DailyChoice.day < day))
    mine = db.get(DailyChoice, (relation, day, actor.member_ref))
    other = db.get(DailyChoice, (relation, day, partner.member_ref))
    for row, author, recipient in (
        (mine, account.account_id, peer.account_id),
        (other, peer.account_id, account.account_id),
    ):
        if row and (row.author, row.recipient) != (author, recipient):
            raise denied
    return relation, day, account.account_id, peer.account_id, mine, other


def cipher(request):
    return AESGCM(hmac.digest(request.app.state.key, b"daily-question-v1", "sha256"))


def aad(row):
    return f"{row.relation}/{row.day}/{row.member}/{row.author}/{row.recipient}".encode()


def reveal(request, row):
    return cipher(request).decrypt(row.answer[:12], row.answer[12:], aad(row)).decode()


@router.post("", operation_id="dailyQuestion")
def read_question(
    body: PhotoScope, current: Current, db: DB, request: Request, response: Response
) -> QuestionBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, _, mine, other = context(body, current, db)
    own = reveal(request, mine) if mine and mine.answer else ""
    shared = reveal(request, other) if own and other and other.answer else ""
    board = QuestionBoard(
        day=day,
        relation=relation,
        prompt=PROMPTS[date.fromisoformat(day).weekday()],
        mine=own,
        peer=shared,
        skipped=mine is not None and not mine.answer,
    )
    if own:
        db.add(
            QuestionAccess(
                relation=relation, day=day, actor=actor, action="reveal" if shared else "self"
            )
        )
    db.commit()
    return board


class ChoiceReceipt(Model):
    saved: bool


@router.post("/choose", operation_id="chooseQuestion")
def choose_question(
    body: QuestionChoice, current: Current, db: DB, request: Request
) -> ChoiceReceipt:
    relation, day, actor, peer, row, _ = context(body, current, db)
    if body.relation != relation:
        raise HTTPException(403, "partner_unavailable")
    if body.day != day:
        raise HTTPException(409, "question_changed")
    answer = body.answer.strip()
    if (body.action == "answer") != bool(answer) or "\x00" in answer:
        raise HTTPException(422, "invalid_answer")

    if row is None:
        row = DailyChoice(
            relation=relation, day=day, member=body.member, author=actor, recipient=peer, answer=b""
        )
        db.add(row)
        if answer:
            nonce = os.urandom(12)
            row.answer = nonce + cipher(request).encrypt(nonce, answer.encode(), aad(row))
    elif answer:
        if not row.answer or reveal(request, row) != answer:
            raise HTTPException(409, "question_changed")
    else:
        row.answer = b""
        # Invalidate the existing selection, including the actual prompt if
        # today’s prompt catalogue changed. Do not create one for a plain skip.
        sources = db.scalars(
            select(MonthlyEvent.source)
            .where(
                MonthlyEvent.relation == relation,
                MonthlyEvent.actor == actor,
                MonthlyEvent.source.startswith(f"{day}/question/"),
                MonthlyEvent.event == "agree",
            )
            .distinct()
        )
        for source in sources:
            db.add(MonthlyEvent(relation=relation, actor=actor, source=source, event="cancel"))
    db.add(QuestionAccess(relation=relation, day=day, actor=actor, action=body.action))
    db.commit()
    return ChoiceReceipt(saved=True)


class WishEdit(PhotoScope):
    relation: UUID
    action: Literal["list", "add", "plan", "accept", "cancel", "finish", "link", "unlink"]
    ref: UUID
    title: str = Field(default="", max_length=80)
    day: str = Field(default="", max_length=10)
    revision: int = 0
    story: str = Field(default="", max_length=36)


class WishItem(Model):
    ref: UUID
    title: str
    revision: int
    private_revision: int
    proposed: str
    mine: bool
    planned: str
    done: str
    story: str


class WishBoard(Model):
    day: str
    items: list[WishItem]


def story_version(db, actor, story, done):
    if not done or not story:
        return False
    try:
        row = db.get(PrivateRecord, (actor, "diary", UUID(str(story))))
        if not row or not row.payload:
            return False
        data = json.loads(row.payload)
        if (
            data.get("subject") != "自己"
            or data.get("date")
            or data.get("_privateDraft") is not None
        ):
            return 0
        if data.get("author") != db.get(Account, actor).public_id or any(
            k in data
            for k in (
                "memberKey",
                "journalFamily",
                "viewOnly",
                "revoked",
                "expiresAt",
                "receivedFrom",
                "sourceAuthor",
                "copiedFrom",
                "proxy",
                "draft",
                "recipients",
                "received",
                "copyOf",
                "onBehalfOf",
            )
        ):
            return 0
        stamp = datetime.fromisoformat(data.get("occurredAt") or data["time"])
        zone = timezone(timedelta(hours=8))
        if stamp.tzinfo:
            stamp = stamp.astimezone(zone)
        return (
            "trashedAt" not in data
            and data.get("kind", "日记") in ("时光日记", "日记")
            and stamp.date().isoformat() == done
            and row.version
        )
    except (ValueError, TypeError, KeyError):
        return False


def wish_title(request, w):
    box = AESGCM(hmac.digest(request.app.state.key, b"couple-wish-v1", "sha256"))
    aad = f"{w.relation}/{w.ref}/{w.author}/{w.peer}".encode()
    return box.decrypt(w.sealed[:12], w.sealed[12:], aad).decode()


@router.post("/wishes", operation_id="coupleWishes")
def wishes(
    body: WishEdit, current: Current, db: DB, request: Request, response: Response
) -> WishBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, peer, _, _ = context(body, current, db)
    if body.relation != relation:
        raise HTTPException(403, "partner_unavailable")
    conflict = HTTPException(409, "wish_changed")
    box = AESGCM(hmac.digest(request.app.state.key, b"couple-wish-v1", "sha256"))

    def aad_for(w):
        return f"{relation}/{w.ref}/{w.author}/{w.peer}".encode()

    def title(w):
        if {w.author, w.peer} != {actor, peer}:
            raise HTTPException(403, "partner_unavailable")
        return wish_title(request, w)

    w = db.get(CoupleWish, (relation, body.ref))
    if body.action == "add":
        value = body.title.strip()
        if not value or "\x00" in value:
            raise conflict
        if w:
            if w.author != actor or title(w) != value:
                raise conflict
        else:
            w = CoupleWish(
                relation=relation, ref=body.ref, author=actor, peer=peer, planned="", done=""
            )
            nonce = os.urandom(12)
            w.sealed = nonce + box.encrypt(nonce, value.encode(), aad_for(w))
            db.add(w)
    elif body.action != "list":
        if not w:
            raise conflict
        title(w)
        if body.action in ("plan", "accept", "cancel", "finish"):
            if body.revision != w.revision or w.done:
                raise conflict
            w.revision += 1
        if body.action == "plan":
            try:
                planned = date.fromisoformat(body.day).isoformat()
            except ValueError:
                raise conflict
            if w.planned or planned < day:
                raise conflict
            w.planned = planned
            w.proposed_by = actor
        elif body.action == "accept":
            if w.proposed_by != peer or w.planned < day or body.day != w.planned:
                raise conflict
            w.proposed_by = None
        elif body.action == "cancel":
            if not w.planned:
                raise conflict
            w.planned = ""
            w.proposed_by = None
        elif body.action == "finish":
            if not w.planned or w.proposed_by or w.planned > day:
                raise conflict
            w.done = day
        else:
            side = "author" if actor == w.author else "peer"
            version = story_version(db, actor, body.story, w.done)
            if not version or body.revision != getattr(w, side + "_revision"):
                raise conflict
            if body.action == "unlink" and str(getattr(w, side + "_story")) != body.story:
                raise conflict
            setattr(w, side + "_story", UUID(body.story) if body.action == "link" else None)
            setattr(w, side + "_version", version if body.action == "link" else 0)
            setattr(w, side + "_revision", body.revision + 1)
    db.flush()
    items = []
    for row in db.scalars(
        select(CoupleWish).where(CoupleWish.relation == relation).order_by(CoupleWish.ref)
    ):
        story = row.author_story if actor == row.author else row.peer_story
        items.append(
            WishItem(
                ref=row.ref,
                title=title(row),
                revision=row.revision,
                private_revision=row.author_revision if actor == row.author else row.peer_revision,
                proposed=row.planned if row.proposed_by else "",
                mine=row.proposed_by == actor,
                planned="" if row.proposed_by else row.planned,
                done=row.done,
                story=str(story)
                if story
                and story_version(db, actor, story, row.done)
                == (row.author_version if actor == row.author else row.peer_version)
                else "",
            )
        )
    db.add(QuestionAccess(relation=relation, day=day, actor=actor, action="wish_" + body.action))
    db.commit()
    return WishBoard(day=day, items=items)


class NoteEdit(PhotoScope):
    action: Literal["list", "send", "withdraw", "play"]
    relation: UUID
    ref: UUID
    reply: str = Field(default="", max_length=36)
    kind: Literal["text", "emoji", "voice", ""] = ""
    value: str = Field(default="", max_length=1280060)


class NoteItem(Model):
    ref: UUID
    mine: bool
    reply: str
    kind: str
    value: str


class NoteBoard(Model):
    items: list[NoteItem]
    audio: str


@router.post("/notes", operation_id="coupleNotes")
def notes(
    body: NoteEdit, current: Current, db: DB, request: Request, response: Response
) -> NoteBoard:
    from .oral_history import validate_audio

    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, peer, _, _ = context(body, current, db)
    denied = HTTPException(403, "partner_unavailable")
    conflict = HTTPException(409, "note_changed")
    if relation != body.relation:
        raise denied
    box = AESGCM(hmac.digest(request.app.state.key, b"couple-note-v1", "sha256"))

    def aad_for(row):
        if {row.author, row.peer} != {actor, peer}:
            raise denied
        return f"{relation}/{row.ref}/{row.author}/{row.peer}/{row.reply}".encode()

    def read(row):
        return json.loads(box.decrypt(row.sealed[:12], row.sealed[12:], aad_for(row)))

    def voice(row):
        if not row.voice:
            raise conflict
        return box.decrypt(row.voice[:12], row.voice[12:], b"voice/" + aad_for(row)).decode()

    row = db.get(CoupleNote, (relation, body.ref)) if body.action != "list" else None
    audio = ""
    if body.action == "send":
        value = body.value.strip()
        if body.kind == "voice":
            value = validate_audio(value)
        elif body.kind == "emoji":
            if value not in ("🌙", "❤️", "🤗", "🕊️"):
                raise conflict
        elif body.kind != "text" or not value or len(value) > 300 or "\x00" in value:
            raise conflict
        metadata = [body.kind, "" if body.kind == "voice" else value]
        try:
            reply = UUID(body.reply) if body.reply else None
        except ValueError:
            raise conflict from None
        if row:
            if (
                row.author != actor
                or not row.sealed
                or row.reply != reply
                or read(row) != metadata
                or (body.kind == "voice" and voice(row) != value)
            ):
                raise conflict
        else:
            if reply:
                parent = db.get(CoupleNote, (relation, reply))
                if not parent or not parent.sealed:
                    raise conflict
                aad_for(parent)
            row = CoupleNote(relation=relation, ref=body.ref, author=actor, peer=peer, reply=reply)
            nonce = os.urandom(12)
            row.sealed = nonce + box.encrypt(nonce, json.dumps(metadata).encode(), aad_for(row))
            if body.kind == "voice":
                iv = os.urandom(12)
                row.voice = iv + box.encrypt(iv, value.encode(), b"voice/" + aad_for(row))
            db.add(row)
    elif body.action == "withdraw":
        if not row or row.author != actor:
            raise denied
        aad_for(row)
        row.sealed = None
        row.voice = None
        row.reply = None
    elif body.action == "play":
        if not row or not row.sealed:
            raise denied
        if read(row)[0] != "voice":
            raise conflict
        audio = voice(row)
    db.flush()
    items = []
    for item in db.scalars(
        select(CoupleNote)
        .where(CoupleNote.relation == relation)
        .order_by(CoupleNote.created_at, CoupleNote.ref)
    ):
        aad_for(item)
        kind, value = read(item) if item.sealed else ("withdrawn", "")
        items.append(
            NoteItem(
                ref=item.ref,
                mine=item.author == actor,
                reply=str(item.reply or ""),
                kind=kind,
                value="" if kind == "voice" else value,
            )
        )
    db.add(QuestionAccess(relation=relation, day=day, actor=actor, action="note_" + body.action))
    db.commit()
    return NoteBoard(items=items, audio=audio)


class SeedEdit(PhotoScope):
    relation: UUID
    action: Literal["read", "join", "leave", "decorate", "remove"]
    source: str = Field(max_length=36)
    revision: int


class SeedOption(Model):
    source: str
    label: str


class SeedBoard(Model):
    relation: UUID
    revision: int
    different: bool
    selected: str
    options: list[SeedOption]
    earned: bool
    decorated: bool


@router.post("/seedling", operation_id="sharedSeedling")
def seedling(
    body: SeedEdit, current: Current, db: DB, request: Request, response: Response
) -> SeedBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, day, actor, peer, mine, other = context(body, current, db)
    if relation != body.relation:
        raise HTTPException(403, "partner_unavailable")
    row = db.get(Seedling, relation)
    if row is None:
        row = Seedling(
            relation=relation,
            first="",
            second="",
            first_revision=0,
            second_revision=0,
            decorated=False,
            revision=0,
        )
    side = "first" if actor < peer else "second"

    def earned():
        return bool(row.first and row.first == row.second)

    options = []
    if not earned():
        if mine and other and mine.answer and other.answer:
            options.append(SeedOption(source=day, label="今天的双人问答"))
        for w in db.scalars(
            select(CoupleWish)
            .where(CoupleWish.relation == relation, CoupleWish.done != "")
            .order_by(CoupleWish.done.desc(), CoupleWish.ref)
        ):
            if {w.author, w.peer} != {actor, peer}:
                raise HTTPException(403, "partner_unavailable")
            options.append(
                SeedOption(source=str(w.ref), label=f"{w.done} · {wish_title(request, w)}")
            )

    action = body.action
    conflict = HTTPException(409, "seedling_changed")
    if action != "read":
        if action in ("join", "leave"):
            target = body.source if action == "join" else ""
            if (
                action == "join"
                and (not target or target != getattr(row, side))
                and target not in {o.source for o in options}
            ):
                raise conflict
            field = side
        else:
            if not earned():
                raise conflict
            field = "decorated"
            target = action == "decorate"
        if target != getattr(row, field):
            # A partner editing their own choice cannot invalidate mine.
            # Only writes to the same slot since my snapshot conflict.
            if field == side:
                if (
                    earned()
                    or not getattr(row, side + "_revision") <= body.revision <= row.revision
                ):
                    raise conflict
                setattr(row, side + "_revision", row.revision + 1)
            elif row.revision != body.revision:
                raise conflict
            setattr(row, field, target)
            row.revision += 1
            db.add(row)
    board = SeedBoard(
        relation=relation,
        revision=row.revision,
        different=bool(row.first and row.second and not earned()),
        selected="" if earned() else getattr(row, side),
        options=[] if earned() else options,
        earned=earned(),
        decorated=row.decorated,
    )
    db.commit()
    return board


class AppointmentEdit(PhotoScope):
    relation: UUID
    revision: int
    action: Literal["read", "send", "withdraw", "ring", "mute", "close", "claim"]
    due: int
    kind: Literal["wake", "meet"]


class AppointmentBoard(Model):
    relation: UUID
    revision: int
    mine: bool
    kind: str
    due: int
    mode: str
    deliver: bool
    ready: bool


def appointment_now():
    return int(datetime.now(UTC).timestamp())


@router.post("/appointment", operation_id="coupleAppointment")
def appointment(body: AppointmentEdit, current: Current, db: DB) -> AppointmentBoard:
    relation, _, me, peer, _, _ = context(body, current, db)
    row = db.get(Appointment, relation)
    denied = HTTPException(403, "partner_unavailable")
    stale = HTTPException(409, "appointment_changed")
    if relation != body.relation or (row and {row.author, row.recipient} != {me, peer}):
        raise denied
    revision = row.revision if row else 0
    action = body.action
    if action != "read" and body.revision != revision:
        raise stale
    now = appointment_now()
    deliver = False
    if action == "send":
        if not now < body.due <= min(now + 30 * 86400, 2147483647) or (
            row and row.mode != "withdrawn" and now < row.due + 60
        ):
            raise stale
        if not row:
            row = Appointment(relation=relation)
            db.add(row)
        row.author, row.recipient = me, peer
        row.kind, row.due, row.mode = body.kind, body.due, "pending"
        row.author_sent = row.recipient_sent = False
        row.revision = revision + 1
    elif action not in ("read", "claim"):
        if not row or row.mode == "withdrawn" or now >= row.due:
            raise stale
        if (action == "withdraw") != (row.author == me):
            raise denied
        if row.mode == "close" and action != "withdraw":
            raise stale
        row.mode = "withdrawn" if action == "withdraw" else action
        row.revision += 1

    mode = row.mode if row else "empty"
    if row and now >= row.due + 60:
        mode = "expired"
    mine = bool(row and row.author == me)
    ready = bool(
        row
        and row.due <= now < row.due + 60
        and mode != "withdrawn"
        and (not row.author_sent if mine else mode in ("mute", "ring") and not row.recipient_sent)
    )
    # Claim once under the family lock, even if the response is lost.
    if action == "claim" and ready:
        if mine:
            row.author_sent = True
        else:
            row.recipient_sent = True
        deliver = True
    visible = mode not in ("empty", "withdrawn", "expired")
    board = AppointmentBoard(
        relation=relation,
        revision=row.revision if row else 0,
        mine=mine,
        kind=row.kind if visible else "",
        due=row.due if visible else 0,
        mode=mode,
        ready=ready and not deliver,
        deliver=deliver,
    )
    db.commit()
    return board


class CheckInEdit(PhotoScope):
    relation: UUID
    request_id: UUID
    action: Literal["read", "send", "cancel"]
    kind: Literal["arrival", "departure"]
    point: str = Field(
        max_length=24,
        pattern=r"^$|^-?([0-8]?\d\.\d{4}|90\.0000),-?(1[0-7]\d\.\d{4}|\d?\d\.\d{4}|180\.0000)$",
    )


class CheckInItem(Model):
    point: str
    ticket: UUID
    mine: bool
    kind: str
    sent: int
    visible: bool
    remaining: int


class CheckInBoard(Model):
    items: list[CheckInItem]


@router.post("/check-in", operation_id="manualCheckIn")
def check_in(
    body: CheckInEdit, current: Current, db: DB, request: Request, response: Response
) -> CheckInBoard:
    response.headers["Cache-Control"] = "no-store"
    relation, _, me, peer, _, _ = context(body, current, db)
    denied = HTTPException(403, "partner_unavailable")
    if body.relation != relation:
        raise denied
    box = AESGCM(hmac.digest(request.app.state.key, b"manual-check-in-v1", "sha256"))
    now = appointment_now()
    ticket = body.request_id

    def binding(item):
        if {item.author, item.recipient} != {me, peer}:
            raise denied
        return f"{relation}/{item.ticket}/{item.author}/{item.recipient}/{item.sent}".encode()

    def unpack(item):
        return box.decrypt(item.payload[:12], item.payload[12:], binding(item))

    def audit():
        db.add(CheckInAudit(relation=relation, ticket=ticket, actor=me, event=body.action, at=now))

    row = db.get(CheckIn, (relation, ticket))
    if body.action == "send":
        payload = bytes([body.kind == "arrival"]) + hmac.digest(
            request.app.state.key, ticket.bytes + body.point.encode(), "sha256"
        )
        if row:
            if row.author != me or unpack(row) != payload:
                raise HTTPException(409, "check_in_changed")
        else:
            row = CheckIn(
                relation=relation, ticket=ticket, author=me, recipient=peer, sent=now, stopped=False
            )
            nonce = os.urandom(12)
            if body.point:
                iv = os.urandom(12)
                row.location = iv + box.encrypt(iv, body.point.encode(), binding(row) + b"/point")
            row.payload = nonce + box.encrypt(nonce, payload, binding(row))
            db.add(row)
            audit()
    elif body.action == "cancel":
        if not row:
            raise denied
        binding(row)
        if not row.stopped:
            row.location = None
            row.stopped = True
            audit()
    db.flush()
    db.execute(
        update(CheckIn)
        .where(
            CheckIn.relation == relation, CheckIn.sent <= now - 900, CheckIn.location.is_not(None)
        )
        .values(location=None)
    )
    items = []
    recent = (
        select(CheckIn.ticket)
        .where(CheckIn.relation == relation)
        .order_by(CheckIn.sent.desc(), CheckIn.ticket)
        .limit(30)
    )
    for item in db.scalars(
        select(CheckIn)
        .where(CheckIn.ticket.in_(recent) | CheckIn.location.is_not(None))
        .where(CheckIn.relation == relation)
        .order_by(CheckIn.sent.desc(), CheckIn.ticket)
    ):
        arrival = unpack(item)[0]
        attached = item.location
        left = max(0, item.sent + 900 - now) if attached and not item.stopped else 0
        if len(items) < 30 or left:
            items.append(
                CheckInItem(
                    ticket=item.ticket,
                    mine=item.author == me,
                    kind="arrival" if arrival else "departure",
                    sent=item.sent,
                    point=box.decrypt(
                        attached[:12], attached[12:], binding(item) + b"/point"
                    ).decode()
                    if left
                    else "",
                    visible=left > 0,
                    remaining=left,
                )
            )
    db.commit()
    return CheckInBoard(items=items)
