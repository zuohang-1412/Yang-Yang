import hashlib
import secrets
from datetime import timedelta
from typing import Literal
from uuid import uuid4

from fastapi import HTTPException
from sqlalchemy import func, select

from yangyang.identity.models import Account

from .api import (
    DB,
    Current,
    Model,
    PartnerRequest,
    Profile,
    invite_partner,
    profile,
    require_new_home,
    router,
    target,
)
from .models import FaceCode


class FaceAction(Model):
    action: Literal["issue", "pair", "claim", "check", "send", "cancel"]
    relation: Literal["partner_new_home"]
    code: str
    expected: str


class FaceResult(Model):
    code: str
    peer: list[Profile]


@router.post("/face-code", operation_id="faceCode")
def face_code(body: FaceAction, current: Current, db: DB) -> FaceResult:
    actor = current[1]
    if body.action in ("issue", "pair", "claim"):
        require_new_home(db, current[2])
    code = "YYP1-" + secrets.token_urlsafe(32) if body.action == "issue" else body.code
    if body.action == "pair":
        code = "".join(secrets.choice("23456789ABCDEFGHJKLMNPQRSTUVWXYZ") for _ in range(10))
    digest = hashlib.sha256(code.encode()).hexdigest()
    result = FaceResult(code="", peer=[])
    if body.action in ("pair", "issue"):
        db.add(
            FaceCode(
                digest=digest,
                owner=actor.account_id,
                deadline=db.scalar(select(func.clock_timestamp())) + timedelta(minutes=5),
            )
        )
        db.commit()
        return FaceResult(code=code, peer=[])

    row = db.get(FaceCode, digest, with_for_update=True)
    invalid = HTTPException(409, "face_unavailable")
    if not row or row.closed or row.deadline <= db.scalar(select(func.clock_timestamp())):
        raise invalid
    if body.action == "claim":
        if row.receiver or row.owner == actor.account_id:
            raise invalid
        row.receiver = actor.account_id
        peer = row.owner
    else:
        if row.owner != actor.account_id:
            raise invalid
        if body.action == "cancel":
            row.closed = True
            db.commit()
            return result
        peer = row.receiver
    if peer:
        account = db.get(Account, peer)
        result = FaceResult(code="", peer=[profile(*target(db, actor, account.public_id))])
    if body.action == "send":
        if not result.peer or body.expected != result.peer[0].yangyang_id:
            raise invalid
        row.closed = True
        # 同一事务内消费凭据并发出普通邀请，反向待处理邀请必须另行核对。
        invitation = invite_partner(
            PartnerRequest(yangyang_id=body.expected, request_id=uuid4(), intent="new_family"),
            current,
            db,
        )
        if invitation.direction != "sent":
            raise HTTPException(409, "already_invited")
        return result
    db.commit()
    return result
