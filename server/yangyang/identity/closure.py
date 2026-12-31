import hmac
import json
import secrets
from datetime import timedelta
from uuid import uuid4

from fastapi import APIRouter, HTTPException, Request
from pydantic import Field, StrictBool
from sqlalchemy import delete, func, select, update

from yangyang.care.models import CareGrant
from yangyang.care.scope import temporary_source
from yangyang.children.models import ChildManager, ChildOrigin, GrowthEntry, ParentLink
from yangyang.family.admin import adult
from yangyang.family.allowance import Agreement
from yangyang.family.annual import Selection
from yangyang.family.child_works import ChildWork
from yangyang.family.content import KEYS, content_list
from yangyang.family.focus import StudyClock
from yangyang.family.models import Family, Membership
from yangyang.family.weekend import Weekend

from .api import (
    DB,
    Current,
    change_scope,
    check_available,
    digest,
    lock_self,
)
from .cards import Opening
from .models import Challenge, Community, DeviceSession, Person
from .passwords import verify_password
from .personal_entries import PrivateAnniversaries, PrivateLetter
from .records import PrivateRecord, PrivateVideoBlock
from .schema import Model, PasswordProof, Problem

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
    report: str


def scope(current):
    return "closure:" + change_scope(current)


def impact(db, current, report=None):
    _, account, person = current
    uid = account.account_id
    personal = f"{person.nickname} · {account.public_id}"
    lines = [
        f"个人资料｜{personal}\n确认后停用账号，所有设备退出。删除手机号与密码摘要，普通昵称改为已注销，孩子档案保留。"
    ]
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
        if g.manager_ref and (
            (
                g.code_hash
                and (
                    g.recipient_id == uid
                    or g.created_at + timedelta(minutes=10)
                    <= db.scalar(select(func.clock_timestamp()))
                )
            )
            or not temporary_source(db, g)
        ):
            continue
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
    if report is not None:
        report.extend(
            [
                "共享空间｜原家庭保留，本人访问及管理权限停用，括号标注原职责\n"
                + ("、".join(homes) or "无"),
                "共同记录｜成长代记归孩子档案，保留作者关联\n"
                + ("、".join(str(e.entry_id)[-6:] for e in entries) or "无成长代记"),
                "授权｜双方素材访问授权停用，照护撤销。他人原件与有效独立副本保留\n"
                + ("\n".join(sorted(grants)) or "无"),
                "孩子独立档案｜保留，代管状态如下\n" + ("、".join(kids) or "无代管"),
            ]
        )
    result = Preview(ticket="", ready=ready, impact="\n\n".join(lines))
    return result, json.dumps([result.impact, snapshot], sort_keys=True)


def check_phone(db, account):
    if not account.phone_key:
        raise HTTPException(409, "binding_required")
    check_available(db, account.phone_key)


@router.post("/preview", operation_id="closurePreview")
def preview(body: PasswordProof, request: Request, db: DB, current: Current) -> Preview:
    account, _ = lock_self(db, current)
    check_phone(db, account)
    verify_password(db, account, body.password)
    binding = scope(current)
    result, snapshot = impact(db, current)
    ticket = secrets.token_hex(32)
    now = db.scalar(select(func.clock_timestamp()))
    db.merge(
        Challenge(
            phone_key=digest(request, "closure", account.public_id),
            challenge_id=uuid4(),
            code_key=digest(request, binding, ticket),
            attempts=0,
            retry_at=now,
            expires_at=now + timedelta(minutes=5),
        )
    )
    # 快照另存于签名后半段
    result.ticket = ticket + digest(request, binding + ticket, snapshot).hex()
    db.commit()
    return result


def verified(body, request, db, current):
    account, _ = lock_self(db, current)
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
    return account, challenge


@router.post("/export", operation_id="closureExport")
def export(body: ExportRequest, request: Request, db: DB, current: Current) -> Archive:
    account, _ = verified(body, request, db, current)
    check_phone(db, account)
    items = []

    def add(home, data, default, source):
        if "trashed_at" in data or "erased" in data:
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
    report = []
    if body.confirmed:
        check_phone(db, account)
        latest, snapshot = impact(db, current, report)
        if not latest.ready or not hmac.compare_digest(
            body.ticket[64:], digest(request, scope(current) + nonce, snapshot).hex()
        ):
            raise HTTPException(409, "review_required")
        person = current[2]
        child = db.get(ChildOrigin, person.person_id) or db.scalar(
            select(ParentLink).where(ParentLink.child_id == person.person_id)
        )
        if not child:
            person.nickname = "已注销"
        person.family_avatar = None
        person.family_avatar_photo = None
        account.phone_key = None
        account.password_hash = None
        account.failed_attempts = 0
        account.locked_until = None
        report.insert(
            0,
            "个人信息｜手机号与密码摘要已删除。"
            + ("孩子档案昵称保留。" if child else "昵称已替换。"),
        )
        report.append(
            "待处理｜原账号素材如有留存，已限制访问，待核对期限。\n待处理｜各设备私密数据按账号隔离，待逐机清理。"
        )
        db.execute(delete(PrivateVideoBlock).where(PrivateVideoBlock.owner == account.account_id))
        db.execute(
            delete(Weekend).where(
                (Weekend.child == current[2].person_id) | (Weekend.parent == account.account_id)
            )
        )
        db.execute(
            delete(Agreement).where(
                (Agreement.child == current[2].person_id) | (Agreement.parent == account.account_id)
            )
        )
        db.execute(
            delete(Selection).where(
                (Selection.child == current[2].person_id) | (Selection.parent == account.account_id)
            )
        )
        db.execute(delete(StudyClock).where(StudyClock.owner == account.account_id))
        db.execute(delete(ChildWork).where(ChildWork.owner == account.account_id))
        db.execute(
            update(ChildWork)
            .where(ChildWork.reader["publicId"].as_string() == account.public_id)
            .values(reader={}, revision=ChildWork.revision + 1)
        )
        db.execute(delete(PrivateRecord).where(PrivateRecord.owner == account.account_id))
        db.execute(
            delete(PrivateAnniversaries).where(PrivateAnniversaries.owner == account.account_id)
        )
        db.execute(delete(Opening).where(Opening.owner == account.account_id))
        db.execute(delete(PrivateLetter).where(PrivateLetter.owner == account.account_id))
        from .moderation import retire

        retire(db, account)
        db.execute(delete(Community).where(Community.owner == account.account_id))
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
    return Receipt(submitted=body.confirmed, report="\n\n".join(report))
