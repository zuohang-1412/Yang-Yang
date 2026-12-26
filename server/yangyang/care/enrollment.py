import base64
from datetime import date
from io import BytesIO
from uuid import UUID

from fastapi import APIRouter, HTTPException, Response
from PIL import Image
from pydantic import Field
from sqlalchemy import func, select

from yangyang.children.models import ChildManager
from yangyang.family.elder_models import ElderInvitation, ElderLink
from yangyang.family.models import Family
from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

from .api import managed_rows
from .models import Enrollment
from .scope import eligible

router = APIRouter(prefix="/v1", responses={s: {"model": Problem} for s in (401, 403, 409, 422)})
URL = "/enrollment"
PROOFS = ("体检", "接种凭证")


class EnrollmentRequest(Model):
    request_id: UUID
    family_id: UUID
    child_ref: UUID
    authorization_ref: UUID
    action: str = ""
    revision: int = 0
    kind: str = ""
    content: str = Field(default="", max_length=1400000)
    recipient_ref: str = ""


class EnrollmentItem(Model):
    request_id: UUID
    family_id: str
    child_ref: str
    authorization_ref: str
    child: str
    kind: str
    content: str
    revision: int
    reader: str
    mine: bool


class EnrollmentChild(Model):
    child_ref: UUID
    authorization_ref: UUID
    family_id: UUID
    family_name: str
    child_name: str
    child_number: int


class EnrollmentList(Model):
    children: list[EnrollmentChild]
    items: list[EnrollmentItem]


def parents(current):
    rows = managed_rows(current).subquery()
    return (
        select(rows)
        .join(ChildManager, ChildManager.authorization_ref == rows.c.authorization_ref)
        .where(ChildManager.role == "primary")
    )


def recipients(item):
    return eligible(item.owner).where(
        Family.family_id == item.family,
        ElderLink.child_id == item.child,
        ChildManager.authorization_ref == item.authorization,
    )


@router.get(URL, operation_id="enrollment")
def enrollment(current: Current, db: DB, response: Response) -> EnrollmentList:
    response.headers["Cache-Control"] = "no-store"
    actor = current[1].account_id
    sources = {r.authorization_ref: r for r in db.execute(parents(current))}
    links = select(ElderInvitation.invitation_id).where(ElderInvitation.recipient_id == actor)
    result = []
    for item in db.scalars(
        select(Enrollment)
        .where((Enrollment.owner == actor) | Enrollment.invitation.in_(links))
        .order_by(Enrollment.kind, Enrollment.id)
    ):
        mine = actor == item.owner
        reader = (
            db.execute(recipients(item).where(ElderLink.invitation_id == item.invitation)).first()
            if item.invitation
            else None
        )
        if mine:
            source = sources.get(item.authorization)
            if not source or source.family_id != item.family or source.person_id != item.child:
                continue
        elif reader and reader.recipient_id == actor and item.kind in PROOFS:
            source = reader
        else:
            continue
        result.append(
            EnrollmentItem(
                request_id=item.id,
                family_id=str(item.family) if mine else "",
                child_ref=str(source.child_ref) if mine else "",
                authorization_ref=str(item.authorization) if mine else "",
                child=source.child_name,
                kind=item.kind,
                content=item.content,
                revision=item.revision if mine else 0,
                reader=(
                    f"{reader.recipient_name} · {reader.yangyang_id}" if reader else "授权已失效"
                )
                if mine and item.invitation
                else "",
                mine=mine,
            )
        )
    return EnrollmentList(
        items=result,
        children=[
            EnrollmentChild(**{key: getattr(r, key) for key in EnrollmentChild.model_fields})
            for r in sources.values()
        ],
    )


PNG = "data:image/png;base64,"


def proof(value, kind):
    if not value.startswith(PNG):
        if len(value) > 500 or "\x00" in value:
            raise HTTPException(409, "enrollment_changed")
        return value
    try:
        raw = base64.b64decode(value[len(PNG) :], validate=True)
        if not raw.endswith(bytes.fromhex("0000000049454e44ae426082")):
            raise ValueError
        with Image.open(BytesIO(raw), formats=["PNG"]) as check:
            check.verify()
        if len(raw) > 1048576 or kind not in PROOFS:
            raise ValueError
        with Image.open(BytesIO(raw), formats=["PNG"]) as image:
            if (
                image.width * image.height > 4000000
                or image.is_animated
                or image.mode not in ("RGB", "RGBA", "L", "LA", "P")
            ):
                raise ValueError
            clean = image.convert("RGBA")
            clean.info.clear()
            output = BytesIO()
            clean.save(output, "PNG")
            if output.tell() > 1048576:
                raise ValueError
            return PNG + base64.b64encode(output.getvalue()).decode()
    except (ValueError, OSError, SyntaxError, Image.DecompressionBombError):
        raise HTTPException(409, "enrollment_changed") from None


@router.post(URL, operation_id="changeEnrollment")
def change(body: EnrollmentRequest, current: Current, db: DB, response: Response) -> EnrollmentList:
    actor = current[1].account_id
    denied = HTTPException(403, "enrollment_denied")
    conflict = HTTPException(409, "enrollment_changed")
    source = db.execute(
        parents(current)
        .where(ChildManager.authorization_ref == body.authorization_ref)
        .with_for_update(of=ChildManager)
    ).first()
    if not source or source.family_id != body.family_id or source.child_ref != body.child_ref:
        raise denied
    item = db.get(Enrollment, (actor, body.request_id), with_for_update=True)
    if item and (
        item.authorization != body.authorization_ref
        or item.family != body.family_id
        or item.child != source.person_id
    ):
        raise denied
    if body.action == "":
        value = proof(body.content.strip(), body.kind)
        if (
            not value
            or body.kind not in (*PROOFS, "应交材料", "截止日")
            or body.recipient_ref
            or body.revision
        ):
            raise conflict
        if body.kind == "截止日":
            try:
                if date.fromisoformat(value).isoformat() != value:
                    raise ValueError
            except ValueError:
                raise conflict from None
        if not item:
            db.add(
                Enrollment(
                    owner=actor,
                    id=body.request_id,
                    family=body.family_id,
                    child=source.person_id,
                    authorization=body.authorization_ref,
                    kind=body.kind,
                    content=value,
                    revision=1,
                )
            )
        elif (item.kind, item.content) != (body.kind, value):
            raise conflict
    else:
        if not item or item.kind not in PROOFS:
            raise denied
        if item.revision != body.revision:
            raise conflict
        if body.action == "share" and not item.invitation:
            target = next(
                (
                    r
                    for r in db.execute(
                        recipients(item).with_for_update(of=[ElderLink, ElderInvitation])
                    )
                    if str(r.recipient_ref) == body.recipient_ref
                ),
                None,
            )
            if not target:
                raise denied
            item.invitation = target.invitation_id
        elif body.action == "revoke" and item.invitation:
            item.invitation = None
        else:
            raise conflict
        item.revision += 1
    # 行锁等待和图片解码都可能跨过会话或代管期限。在同一事务复核后才提交。
    db.flush()
    if not db.execute(
        parents(current).where(ChildManager.authorization_ref == body.authorization_ref)
    ).first():
        raise denied
    if (
        body.action == "share"
        and not db.execute(
            recipients(item).where(ElderLink.invitation_id == item.invitation)
        ).first()
    ):
        raise denied
    result = enrollment(current, db, response)
    if db.scalar(select(func.clock_timestamp())) >= current[0].expires_at:
        raise denied
    db.commit()
    return result
