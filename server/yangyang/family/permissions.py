"""Only disclose the current user's own shares and addressed requests."""

from datetime import datetime
from hashlib import sha256
from uuid import UUID

from fastapi import HTTPException, Response
from sqlalchemy import String, func, select
from sqlalchemy.orm import Mapped, aliased, mapped_column

from yangyang.care.models import CareGrant
from yangyang.children.models import ChildOrigin, GrowthEntry
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from . import excerpts, interests, privacy
from .api import router
from .child_works import ChildManager, WorkReader, check_device
from .models import Family, Membership


class AssistanceChoice(Base):
    __tablename__ = "assistance_choices"
    token: Mapped[str] = mapped_column(String(64), primary_key=True)
    revision: Mapped[int]
    adjust: Mapped[bool]


class PermissionAction(Model):
    revision: int
    token: str
    adjust: bool


class PermissionItem(PermissionAction):
    family: UUID
    home: str
    name: str
    kind: str
    scope: str
    mine: bool
    saved: bool
    share: bool


class PermissionList(Model):
    items: list[PermissionItem]


def item(link, name, kind, scope, source, mine=True, share=True):
    token = sha256(f"{link.model_dump_json()}/{kind}/{source}".encode()).hexdigest()
    return PermissionItem(
        revision=0,
        token=token,
        family=link.family,
        home=link.home,
        name=name,
        kind=kind,
        scope=f"{link.public_id} · {scope}",
        mine=mine,
        saved=False,
        adjust=False,
        share=share,
    )


def care_history(db, kid):
    # Both real care paths reject bound children. Show only their own
    # invitations in current homes and never the handover notes or codes.
    sender, worker = aliased(Person), aliased(Person)
    g = CareGrant
    q = (
        select(
            g,
            Family,
            sender.nickname.label("sender"),
            worker.nickname.label("worker"),
            func.clock_timestamp().label("now"),
        )
        .select_from(g)
        .join(Family, Family.family_id == g.family_id)
        .join(Membership, (Membership.family_id == g.family_id) & (Membership.person_id == kid))
        .join(sender, sender.account_id == g.sender_id)
        .join(worker, (worker.account_id == g.recipient_id) & (worker.person_id == g.elder_id))
        .where(
            g.child_id == kid,
            g.status.in_(("accepted", "revoked", "expired", "stale")),
            g.code_hash.is_(None),
        )
        .order_by(g.created_at.desc())
    )
    for r in db.execute(q):
        grant = r.CareGrant
        reason = {"revoked": "已撤回", "expired": "已到期", "stale": "来源失效"}.get(grant.status)
        if not reason:
            reason = "已到期" if grant.ends_at <= r.now else "本人已绑定账号，原授权失效"
        mode = "仅查看" if grant.access == "view" else "可代记"
        if grant.history_from and not grant.taken_at and grant.access == "record":
            mode = "待接手，未开通代记"
        category = "睡眠" if grant.category == "sleep" else "饮食"
        source = "临时照护" if grant.manager_ref else "家人照护"
        yield PermissionItem(
            token=sha256(grant.grant_id.bytes).hexdigest(),
            family=r.Family.family_id,
            home=r.Family.name,
            name=r.worker,
            kind="家人照护",
            scope=f"{r.sender}发起{source} · 原范围：{category}，{mode}。{reason}，现在不能查看或代记。",
            mine=False,
            saved=False,
            adjust=False,
            share=False,
            revision=0,
        )


def single_help(db, current, lock=False):
    owner = current[1].account_id
    kid, parent = aliased(Person), aliased(Person)
    child, adult = aliased(Membership), aliased(Membership)
    login = aliased(Account)
    m = ChildManager
    query = (
        select(
            ChildOrigin,
            Family,
            child.member_ref,
            adult.member_ref,
            kid,
            parent,
            login.public_id,
            Account.public_id,
            m,
        )
        .select_from(ChildOrigin)
        .join(kid, kid.person_id == ChildOrigin.child_id)
        .join(login, login.account_id == kid.account_id)
        .join(m, m.child_id == kid.person_id)
        .join(Account, Account.account_id == m.account_id)
        .join(parent, parent.account_id == m.account_id)
        .join(child, child.person_id == kid.person_id)
        .join(adult, (adult.person_id == parent.person_id) & (adult.family_id == child.family_id))
        .join(Family, Family.family_id == child.family_id)
        .where(
            ChildOrigin.transfer["state"].as_string() == "done",
            login.active,
            Account.active,
            (kid.account_id == owner) | (m.account_id == owner),
            kid.account_id != m.account_id,
            m.ends_at <= func.clock_timestamp(),
            m.suspended_at.is_(None),
        )
        .order_by(ChildOrigin.child_id, Family.family_id, m.account_id)
    )
    for origin, home, kref, pref, k, p, kid_id, parent_id, manager in db.execute(
        query.with_for_update() if lock else query
    ):
        mine = k.account_id == owner
        state = origin.transfer
        if (
            manager.ends_at != datetime.fromisoformat(state["completed"])
            or manager.starts_at >= manager.ends_at
        ):
            continue
        rev = state.get("helpRevision", 0)
        for activity, label in (("walk", "散步"), ("read", "共读")):
            # A fresh membership or roster cannot inherit an earlier grant.
            identity = (
                state["ref"],
                home.family_id,
                home.roster_version,
                kref,
                pref,
                k.account_id,
                p.account_id,
                manager.authorization_ref,
                activity,
            )
            scope = sha256(repr(identity).encode()).hexdigest()
            active = state.get("help") == scope
            if not mine and not active:
                continue
            token = sha256(
                repr((scope, owner, k.nickname, p.nickname, home.name, rev, active)).encode()
            ).hexdigest()
            yield (
                PermissionItem(
                    token=token,
                    revision=rev,
                    adjust=active,
                    saved=active,
                    share=False,
                    home=home.name,
                    family=home.family_id,
                    name=p.nickname if mine else k.nickname,
                    kind="单项协助 · " + label,
                    mine=mine,
                    scope=f"{parent_id if mine else kid_id} · 仅代记{label}，不能查看历史或恢复代管。"
                    + (f"本次授权已代记 {state.get('helpCount', 0)} 次" if active else ""),
                ),
                origin,
                scope,
                kref,
                activity,
            )


def available(db, current, response, lock=False):
    owner = current[1].account_id
    # Growth delegation uses current household memberships and manager dates.
    # Guardian verification is only required for the separate share grants.
    m = ChildManager
    child, adult = aliased(Membership), aliased(Membership)
    kid, parent = aliased(Person), aliased(Person)
    child_account = aliased(Account)
    q = (
        select(
            m,
            Family,
            kid.nickname.label("child_name"),
            parent.nickname.label("parent_name"),
            child.member_ref.label("kid_ref"),
            adult.member_ref.label("adult_ref"),
            Account.public_id,
            child_account.public_id.label("child_public"),
        )
        .select_from(m)
        .join(kid, kid.person_id == m.child_id)
        .join(child_account, child_account.account_id == kid.account_id)
        .join(Account, Account.account_id == m.account_id)
        .join(parent, parent.account_id == m.account_id)
        .join(child, child.person_id == m.child_id)
        .join(adult, (adult.family_id == child.family_id) & (adult.person_id == parent.person_id))
        .join(Family, Family.family_id == child.family_id)
        .where(
            (kid.account_id == owner) | (m.account_id == owner),
            Account.active,
            child_account.active,
            m.suspended_at.is_(None),
            m.starts_at <= func.clock_timestamp(),
            m.ends_at.is_(None) | (m.ends_at > func.clock_timestamp()),
        )
        .order_by(Family.family_id, m.account_id)
    )
    for r in db.execute(q.with_for_update() if lock else q):
        manager = r.ChildManager
        mine = manager.child_id == current[2].person_id
        identity = r.public_id if mine else r.child_public
        role = "主要代管" if manager.role == "primary" else "共同代管"
        token = sha256(
            f"{manager.authorization_ref}/{r.kid_ref}/{r.adult_ref}/{manager.role}".encode()
        ).hexdigest()
        choice = db.get(AssistanceChoice, token, with_for_update=lock)
        if mine or choice:
            yield (
                PermissionItem(
                    token=token,
                    family=r.Family.family_id,
                    home=r.Family.name,
                    name=r.parent_name if mine else r.child_name,
                    kind="家长协助",
                    scope=f"{role} · {identity} · 本家可代记散步、共读、身高、体重、长牙、换牙和接种。昵称由本人修改，家长不能改生日、手机号、密码或代写私人日记。",
                    mine=mine,
                    saved=choice is not None,
                    adjust=bool(choice and choice.adjust),
                    share=False,
                    revision=choice.revision if choice else 0,
                ),
                None,
            )
    # Both care scopes require an unbound child. An accepted invitation
    # cannot confer access once this person has a login.
    for grant, _, _ in privacy.live(db, current, response, lock):
        if grant.partner.as_child:
            yield (
                item(
                    grant.partner.link,
                    grant.partner.name,
                    grant.kind,
                    "本人主动分享 · 可查看《" + (grant.title or "无标题") + "》",
                    grant.token,
                ),
                grant,
            )
    query = select(interests.Interest).filter_by(owner=owner, active=True)
    for grant in db.scalars(query.with_for_update() if lock else query):
        if interests.live_artist(db, grant):
            link = WorkReader(**grant.target)
            yield (
                item(
                    link,
                    link.nickname,
                    "家庭精选",
                    f"本人主动分享 · 文字副本「{grant.text}」",
                    grant.ticket,
                ),
                grant,
            )
    query = select(excerpts.Excerpt).filter_by(owner=owner, active=True)
    for grant in db.scalars(query.with_for_update() if lock else query):
        if value := excerpts.live(db, grant):
            link = WorkReader(**grant.target)
            yield (
                item(
                    link,
                    link.nickname,
                    "近况片段",
                    f"本人主动分享 · 第{grant.paragraph + 1}段「{value[1]}」",
                    grant.ticket,
                ),
                grant,
            )


@router.get("/family-permissions", operation_id="familyPermissions")
def permissions(current: Current, db: DB, response: Response) -> PermissionList:
    check_device(current, response)
    return PermissionList(
        items=[row for row, _ in available(db, current, response)]
        + list(care_history(db, current[2].person_id))
    )


@router.post("/family-permissions", operation_id="reviewPermission")
def review(
    body: PermissionAction, current: Current, db: DB, response: Response
) -> PermissionAction:
    check_device(current, response)
    lock_self(db, current)
    for row, grant in available(db, current, response, True):
        if not row.mine or body.token != row.token:
            continue
        if not row.share:
            if body.revision != row.revision:
                if body.revision + 1 == row.revision and body.adjust == row.adjust:
                    db.commit()
                    return body
                break
            db.merge(
                AssistanceChoice(token=row.token, adjust=body.adjust, revision=row.revision + 1)
            )
            db.commit()
        elif not body.adjust:
            break
        elif isinstance(grant, interests.Interest):
            interests.revoke_interest(
                excerpts.ExcerptKey(ticket=grant.ticket), current, db, response
            )
        elif isinstance(grant, excerpts.Excerpt):
            excerpts.revoke(excerpts.ExcerptKey(ticket=grant.ticket), current, db, response)
        else:
            privacy.withdraw(grant, current, db, response)
        return body
    raise HTTPException(409, "permission_changed")


class SingleHelpAction(Model):
    token: str
    revision: int
    operation: str


@router.get("/assistance", operation_id="assistanceBoard")
def assistance(current: Current, db: DB, response: Response) -> PermissionList:
    board = permissions(current, db, response)
    board.items.extend(row for row, *_ in single_help(db, current))
    return board


@router.post("/assistance", operation_id="changeAssistance")
def change_help(
    body: SingleHelpAction, current: Current, db: DB, response: Response
) -> SingleHelpAction:
    check_device(current, response)
    for row, origin, scope, member, activity in single_help(db, current, True):
        if row.token != body.token:
            continue
        if row.revision != body.revision:
            break
        lock_self(db, current)
        state = origin.transfer
        if row.mine and body.operation == ("revoke" if row.saved else "grant"):
            change = {"help": scope if not row.saved else None, "helpCount": 0}
        elif not row.mine and body.operation == "record":
            db.add(GrowthEntry(member_ref=member, author=current[1].account_id, activity=activity))
            change = {"helpCount": state["helpCount"] + 1}
        else:
            break
        origin.transfer = state | change | {"helpRevision": row.revision + 1}
        db.commit()
        return body
    raise HTTPException(409, "permission_changed")
