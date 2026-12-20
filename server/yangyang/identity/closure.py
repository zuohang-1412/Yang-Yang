import hmac
import json
import secrets
from datetime import timedelta
from uuid import uuid4

from fastapi import APIRouter, HTTPException, Request
from pydantic import Field, StrictBool
from sqlalchemy import delete, func, select

from yangyang.care.models import CareGrant
from yangyang.children.models import ChildManager, ChildOrigin, GrowthEntry
from yangyang.family.admin import adult
from yangyang.family.content import KEYS, content_list
from yangyang.family.models import Family, Membership

from .api import (
    DB,
    MAX_ATTEMPTS,
    Current,
    authenticate_phone,
    challenge_for,
    change_scope,
    digest,
    lock_self,
)
from .models import Challenge, DeviceSession, Person
from .schema import Model, PhoneChallenge, PhoneProof, PhoneRequest, Problem

router = APIRouter(
    prefix="/v1/me/closure", responses={n: {"model": Problem} for n in (401, 409, 422, 429)}
)


class Preview(Model):
    ticket: str
    ready: bool
    impact: str


class ExportRequest(Model):
    ticket: str = Field(pattern="^[0-9a-f]{128}$")


class Decision(ExportRequest):
    confirmed: StrictBool


class Archive(Model):
    data: str


class Receipt(Model):
    submitted: bool


def scope(current):
    return "closure:" + change_scope(current)


@router.post("/code", operation_id="closureCode")
def code(body: PhoneRequest, request: Request, db: DB, current: Current) -> PhoneChallenge:
    if digest(request, "phone", body.phone) != current[1].phone_key:
        raise HTTPException(409, "binding_required")
    return challenge_for(body, request, db, scope(current), "closure-phone")


def impact(db, current):
    _, account, person = current
    uid = account.account_id
    personal = f"{person.nickname} · {account.public_id}"
    lines = [f"个人资料｜{personal}\n确认后停用账号，所有设备退出。资料待处理，暂不删除。"]
    ready = True
    snapshot = []
    homes = []
    for f, m in db.execute(
        select(Family, Membership)
        .join(Membership)
        .where(Membership.person_id == person.person_id)
        .order_by(Family.family_id)
        .with_for_update()
    ):
        snapshot.append((str(m.member_ref), f.roster_version))
        homes.append(
            f"{f.name} · {str(f.family_id)[-6:]}" + ("（管理名单）" if m.manages_roster else "")
        )
    lines.append("共享空间｜停止本人访问，空间与归属保留\n" + ("、".join(homes) or "无"))
    grants = []
    labels = dict(
        zip(KEYS, ["查看", "互动", "代记", "编辑", "下载", "分享", "导出", "转交"], strict=True)
    )
    assets = {"spring": "春游", "group": "甲乙合影", "home": "居家阅读"}
    for row in content_list(current, db).items:
        if row.grants:
            snapshot.append(
                (
                    str(row.creator),
                    str(row.recipient),
                    row.asset,
                    [(g.key, g.revision) for g in row.grants],
                )
            )
            grants.append(
                f"{row.home} · {row.album}/{assets[row.asset]} · {'给' if row.outgoing else '来自'}{row.name} · "
                + "、".join(labels[g.key] for g in row.grants)
            )
    for g in db.scalars(
        select(CareGrant)
        .where(
            (CareGrant.sender_id == uid) | (CareGrant.recipient_id == uid),
            CareGrant.status.in_(["accepted", "pending"]),
            CareGrant.ends_at > func.now(),
        )
        .with_for_update()
    ):
        grants.append(
            f"照护 · {str(g.grant_id)[-6:]} · {'发出' if g.sender_id == uid else '收到'} · {g.category}/{g.access}"
        )
    lines.append("授权｜素材授权停止使用，相关照护撤销\n" + ("\n".join(sorted(grants)) or "无"))
    entries = db.scalars(
        select(GrowthEntry).where(GrowthEntry.author == uid).order_by(GrowthEntry.entry_id)
    ).all()
    lines.append(
        "共同内容｜保留孩子档案、他人原件和独立副本。本人参与的成长记录保留署名\n"
        + ("、".join(str(e.entry_id)[-6:] for e in entries) or "无成长代记")
    )
    kids = []
    for m, p in db.execute(
        select(ChildManager, Person)
        .join(Person, Person.person_id == ChildManager.child_id)
        .where(ChildManager.account_id == uid, ChildManager.ends_at.is_(None))
        .order_by(Person.person_id)
        .with_for_update()
    ):
        snapshot.append((str(m.authorization_ref), str(m.suspended_at)))
        status = "共同代管随账号停用"
        if m.role == "primary":
            origin = db.get(ChildOrigin, m.child_id, with_for_update=True)
            snapshot.append(origin.handover if origin else None)
            protected = origin and (origin.handover or {}).get("state") == "protected"
            status = "已登记保护，等待处理" if protected else "须先移交主要代管权或登记保护"
            if not protected:
                ready = False
        kids.append(f"{p.nickname} · {str(m.child_id)[-6:]} · {status}")
    lines.append("代管｜" + ("\n".join(kids) or "无"))
    result = Preview(ticket="", ready=ready, impact="\n\n".join(lines))
    return result, json.dumps([result.impact, snapshot], sort_keys=True)


def check_phone(db, account):
    phone = db.get(Challenge, account.phone_key, with_for_update=True)
    if not phone or phone.reassigned:
        raise HTTPException(401, "phone_reassigned")


@router.post("/preview", operation_id="closurePreview")
def preview(body: PhoneProof, request: Request, db: DB, current: Current) -> Preview:
    binding = scope(current)
    challenge, _ = authenticate_phone(body, request, db, binding)
    account, _ = lock_self(db, current)
    if binding != scope(current):
        raise HTTPException(401, "code_expired")
    check_phone(db, account)
    result, snapshot = impact(db, current)
    ticket = secrets.token_hex(32)
    challenge.code_key = digest(request, binding, ticket)
    challenge.attempts = MAX_ATTEMPTS
    challenge.expires_at = func.clock_timestamp() + timedelta(minutes=5)
    challenge.challenge_id = uuid4()
    # 快照另存于签名后半段
    result.ticket = ticket + digest(request, binding + ticket, snapshot).hex()
    db.commit()
    return result


def verified(body, request, db, current):
    nonce = body.ticket[:64]
    challenge = db.scalar(
        select(Challenge)
        .where(
            Challenge.code_key == digest(request, scope(current), nonce),
            Challenge.expires_at > func.clock_timestamp(),
        )
        .with_for_update()
    )
    if not challenge:
        raise HTTPException(401, "code_expired")
    account, _ = lock_self(db, current)
    return account, challenge


@router.post("/export", operation_id="closureExport")
def export(body: ExportRequest, request: Request, db: DB, current: Current) -> Archive:
    account, _ = verified(body, request, db, current)
    check_phone(db, account)
    items = []

    def add(home, data, default, source):
        if "trashed_at" in data:
            return
        items.append(
            {
                "家庭": home,
                "来源": source,
                "标题": data.get("title", default),
                "备注": data.get("note", ""),
                "点赞": data.get("likes", 0),
            }
        )

    for f, m in db.execute(
        select(Family, Membership)
        .join(Membership)
        .where(Membership.person_id == current[2].person_id)
        .order_by(Family.family_id)
        .with_for_update()
    ):
        if adult(db, m):
            add(f.name, m.sample, "春游", "本人")
            add(f.name, m.sample.get("home", {}), "居家阅读", "本人")
    for row in content_list(current, db).items:
        if not row.outgoing and any(g.key == "export" for g in row.grants):
            owner = db.scalar(
                select(Membership).where(Membership.member_ref == row.creator).with_for_update()
            )
            data = owner.sample if row.asset == "spring" else owner.sample.get(row.asset, {})
            add(
                row.home,
                data,
                {"spring": "春游", "home": "居家阅读", "group": "甲乙合影"}[row.asset],
                "获准导出",
            )
    return Archive(
        data=json.dumps(
            {"昵称": current[2].nickname, "秧秧ID": account.public_id, "内容": items},
            ensure_ascii=False,
            indent=2,
        )
    )


@router.post("/decision", operation_id="closureDecision")
def decision(body: Decision, request: Request, db: DB, current: Current) -> Receipt:
    account, challenge = verified(body, request, db, current)
    nonce = body.ticket[:64]
    if body.confirmed:
        check_phone(db, account)
        latest, snapshot = impact(db, current)
        if not latest.ready or not hmac.compare_digest(
            body.ticket[64:], digest(request, scope(current) + nonce, snapshot).hex()
        ):
            raise HTTPException(409, "review_required")
        account.active = False
        account.closure_requested_at = func.clock_timestamp()
        db.execute(delete(DeviceSession).where(DeviceSession.account_id == account.account_id))
        for g in db.scalars(
            select(CareGrant)
            .where(
                (CareGrant.sender_id == account.account_id)
                | (CareGrant.recipient_id == account.account_id),
                CareGrant.status.in_(["accepted", "pending"]),
                CareGrant.ends_at > func.now(),
            )
            .with_for_update()
        ):
            g.status = "revoked"
            g.revoked_at = func.now()
    db.delete(challenge)
    db.commit()
    return Receipt(submitted=body.confirmed)
