import base64
from datetime import date
from io import BytesIO
from uuid import UUID

from fastapi import APIRouter, HTTPException, Response
from PIL import Image, ImageOps
from pydantic import Field
from sqlalchemy import func, select

from yangyang.children.models import ChildManager
from yangyang.family.elder_models import ElderInvitation
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Person
from yangyang.identity.schema import Model, Problem

from .enrollment import EnrollmentChild, parents, recipients
from .models import Artwork
from .scope import eligible, lock_scope

router = APIRouter(prefix="/v1", responses={s: {"model": Problem} for s in (401, 403, 409, 422)})


class ArtworkRequest(Model):
    request_id: UUID
    family_id: UUID
    child_ref: UUID
    authorization_ref: UUID
    created: str
    words: str = Field(max_length=500)
    original: str = Field(max_length=5592408)
    remove: bool
    action: str = ""
    revision: int = 0
    recipient_ref: str = ""


class ArtReader(Model):
    ref: str
    name: str


class ArtView(Model):
    artist: str
    recorder: str
    words: str
    preview: str


def preview(original):
    with Image.open(BytesIO(base64.b64decode(original))) as image:
        pixels = ImageOps.exif_transpose(image).convert("RGBA")
        clean = Image.new("RGB", pixels.size, "white")
        clean.paste(pixels, mask=pixels.getchannel("A"))
        clean.thumbnail((1024, 1024))
        out = BytesIO()
        clean.save(out, "JPEG", quality=88)
        return base64.b64encode(out.getvalue()).decode()


class ArtworkItem(Model):
    request_id: UUID
    family_id: UUID
    child_ref: UUID
    authorization_ref: UUID
    created: str
    words: str
    original: str
    artist: str
    recorder: str

    preview: str = ""
    readers: list[ArtReader] = Field(default=[])
    reader: str = ""
    revision: int = 0


class ArtworkList(Model):
    received: list[ArtView] = Field(default=[])
    children: list[EnrollmentChild]
    items: list[ArtworkItem]


@router.get("/artwork", operation_id="artwork")
def artwork(current: Current, db: DB, response: Response) -> ArtworkList:
    response.headers["Cache-Control"] = "no-store"
    sources = {r.authorization_ref: r for r in db.execute(parents(current))}
    entries = []
    for item in db.scalars(
        select(Artwork)
        .where(
            Artwork.owner == current[1].account_id,
            Artwork.authorization.in_(sources),
            Artwork.original != "",
        )
        .order_by(Artwork.created.desc(), Artwork.id)
    ):
        source = sources[item.authorization]
        if source.family_id == item.family and source.person_id == item.child:
            options = {
                r.invitation_id: ArtReader(
                    ref=str(r.invitation_id), name=f"{r.recipient_name} · {r.yangyang_id}"
                )
                for r in db.execute(recipients(item))
            }
            entries.append(
                ArtworkItem(
                    request_id=item.id,
                    readers=list(options.values()),
                    reader=options[item.invitation].name if item.invitation in options else "",
                    revision=item.revision,
                    family_id=item.family,
                    child_ref=source.child_ref,
                    authorization_ref=item.authorization,
                    created=item.created,
                    words=item.words,
                    original=item.original,
                    preview=preview(item.original),
                    artist=item.artist,
                    recorder=item.recorder,
                )
            )
    received = []
    links = select(ElderInvitation.invitation_id).where(
        ElderInvitation.recipient_id == current[1].account_id
    )
    for item in db.scalars(
        select(Artwork).where(Artwork.invitation.in_(links), Artwork.original != "")
    ):
        query = recipients(item).where(ElderInvitation.invitation_id == item.invitation)
        if db.execute(query).first():
            view = ArtView(
                artist=item.artist,
                recorder=item.recorder,
                words=item.words,
                preview=preview(item.original),
            )
            if (
                db.execute(query).first()
                and db.scalar(
                    select(Artwork.revision).where(
                        Artwork.id == item.id,
                        Artwork.owner == item.owner,
                        Artwork.invitation == item.invitation,
                        Artwork.original != "",
                    )
                )
                == item.revision
            ):
                received.append(view)
    return ArtworkList(
        received=received,
        items=entries,
        children=[
            EnrollmentChild(**{k: getattr(r, k) for k in EnrollmentChild.model_fields})
            for r in sources.values()
        ],
    )


def validate(body):
    try:
        if date.fromisoformat(body.created).isoformat() != body.created or "\x00" in body.words:
            raise ValueError
        raw = base64.b64decode(body.original, validate=True)
        if len(raw) > 4194304:
            raise ValueError
        with Image.open(BytesIO(raw), formats=["PNG", "JPEG"]) as image:
            if image.width * image.height > 16000000 or getattr(image, "is_animated", False):
                raise ValueError
            image.load()
    except (ValueError, OSError, Image.DecompressionBombError, SyntaxError) as error:
        raise HTTPException(409, "invalid_artwork") from error


@router.post("/artwork", operation_id="changeArtwork")
def change(body: ArtworkRequest, current: Current, db: DB, response: Response) -> ArtworkList:
    actor = current[1].account_id
    denied = HTTPException(403, "artwork_denied")
    conflict = HTTPException(409, "artwork_changed")
    target = None
    if body.action == "share":
        target = next(
            (
                r
                for r in db.execute(eligible(actor))
                if str(r.invitation_id) == body.recipient_ref
                and r.family_id == body.family_id
                and r.child_ref == body.child_ref
            ),
            None,
        )
        if not target:
            raise denied
        locked = lock_scope(db, actor, target.recipient_id, body.family_id)
        if not db.execute(
            locked.where(ElderInvitation.invitation_id == target.invitation_id)
        ).first():
            raise denied
    scope = parents(current).where(ChildManager.authorization_ref == body.authorization_ref)
    source = db.execute(scope.with_for_update(of=ChildManager)).first()
    if not source or source.family_id != body.family_id or source.child_ref != body.child_ref:
        raise denied
    item = db.get(Artwork, (actor, body.request_id), with_for_update=True)
    if item and (
        item.authorization != body.authorization_ref
        or item.family != body.family_id
        or item.child != source.person_id
    ):
        raise denied
    if body.action:
        if body.remove or not item or not item.original or body.action not in ("share", "withdraw"):
            raise denied
        invitation = target.invitation_id if target else None
        if item.words != body.words or item.created != body.created:
            raise conflict
        if body.revision == item.revision:
            item.invitation = invitation
            item.revision += 1
        elif item.revision != body.revision + 1 or item.invitation != invitation:
            raise conflict
    elif body.remove:
        if not item:
            raise denied
        if item.original:
            item.revision += 1
        item.invitation = None
        # 保留请求标识，迟到的保存不能复活已删除的原件。
        item.original = item.words = item.created = item.artist = item.recorder = ""
    elif item:
        if not item.original or (item.original, item.created, item.words) != (
            body.original,
            body.created,
            body.words,
        ):
            raise conflict
    else:
        validate(body)
        recorder = db.scalar(select(Person.nickname).where(Person.account_id == actor))
        if not recorder:
            raise denied
        db.add(
            Artwork(
                owner=actor,
                id=body.request_id,
                family=source.family_id,
                child=source.person_id,
                authorization=source.authorization_ref,
                artist=source.child_name,
                recorder=recorder,
                created=body.created,
                words=body.words,
                original=body.original,
            )
        )
    db.flush()
    result = artwork(current, db, response)
    if (
        (
            target
            and not db.execute(
                recipients(item).where(ElderInvitation.invitation_id == target.invitation_id)
            ).first()
        )
        or not db.execute(scope).first()
        or db.scalar(select(func.clock_timestamp())) >= current[0].expires_at
    ):
        raise denied
    db.commit()
    return result
