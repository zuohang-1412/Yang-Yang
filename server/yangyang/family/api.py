from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.orm import Session

from yangyang.children.age_mode import completed_years
from yangyang.children.models import ChildManager, ChildOrigin, ParentLink
from yangyang.children.summary import ChildSummary, children_for
from yangyang.identity.api import DB, Current, profile
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem, Profile

from .elder_models import ElderLink
from .models import (
    ArchiveMark,
    CoupleGrant,
    Family,
    Invitation,
    Membership,
    Partnership,
    WeddingVote,
)

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


# 开发环境的试用期限，按服务端时间计算。
INVITATION_LIFETIME = timedelta(days=7)


class PartnerLookup(Model):
    yangyang_id: str = Field(pattern=r"^YY[0-9]{10}$")


class PartnerRequest(PartnerLookup):
    request_id: UUID
    intent: Literal["new_family"]


class PartnerInvitation(Model):
    invitation_id: UUID
    direction: Literal["sent", "received"]
    partner: Profile
    intent: Literal["new_family"]
    status: Literal["pending", "accepted", "declined", "withdrawn", "expired"]
    expires_at: datetime


class InvitationList(Model):
    items: list[PartnerInvitation]
    history: list[PartnerInvitation]


def require_new_home(db, *people):
    # 普通模拟成人没有儿童来源。独立管理不能替代成年核验。
    ids = sorted(p.person_id for p in people)
    origins = db.scalars(
        select(ChildOrigin)
        .where(ChildOrigin.child_id.in_(ids))
        .order_by(ChildOrigin.child_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    remaining = set(ids)
    for origin in origins:
        remaining.discard(origin.child_id)
        if (
            not origin.birth_date
            or db.scalar(select(completed_years(origin.birth_date))) < 18
            or (origin.transfer or {}).get("state") != "done"
        ):
            raise HTTPException(409, "partner_unavailable")
    if remaining and db.scalar(select(ParentLink).where(ParentLink.child_id.in_(remaining))):
        raise HTTPException(409, "partner_unavailable")
    if db.scalar(
        select(ChildManager).where(
            ChildManager.child_id.in_(ids),
            or_(ChildManager.ends_at.is_(None), ChildManager.ends_at > func.clock_timestamp()),
        )
    ):
        raise HTTPException(409, "partner_unavailable")


def target(db, actor, public_id, *, lock=False):
    if actor.public_id == public_id:
        raise HTTPException(409, "self_invitation")
    stmt = (
        select(Account, Person).join(Person).where(Account.active, Account.public_id == public_id)
    )
    if lock:
        stmt = stmt.with_for_update(key_share=True)
    row = db.execute(stmt).one_or_none()
    if not row:
        raise HTTPException(404, "partner_unavailable")
    return row


@router.post("/partner-candidates", operation_id="lookupPartner")
def lookup(body: PartnerLookup, current: Current, db: DB) -> Profile:
    return profile(*target(db, current[1], body.yangyang_id))


def expired(invite: Invitation, now: datetime) -> bool:
    return invite.status == "pending" and invite.expires_at <= now


def view(invite: Invitation, actor_id: UUID, partner: Profile, now: datetime):
    return PartnerInvitation(
        invitation_id=invite.invitation_id,
        direction="sent" if invite.sender_id == actor_id else "received",
        partner=partner,
        intent=invite.intent,
        status="expired" if expired(invite, now) else invite.status,
        expires_at=invite.expires_at,
    )


@router.post("/partner-invitations", operation_id="invitePartner")
def invite_partner(body: PartnerRequest, current: Current, db: DB) -> PartnerInvitation:
    actor = current[1]
    # 交叉请求按固定顺序锁定两个账号，检查和写入在同一事务完成。
    pair = db.scalars(
        select(Account)
        .where(or_(Account.account_id == actor.account_id, Account.public_id == body.yangyang_id))
        .order_by(Account.account_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    if not actor.active:
        raise HTTPException(401, "sign_in_required")
    other, person = target(db, actor, body.yangyang_id, lock=True)
    require_new_home(db, current[2], person)
    partner = profile(other, person)
    prior = db.scalar(
        select(Invitation).where(
            Invitation.sender_id == actor.account_id, Invitation.request_id == body.request_id
        )
    )
    now = db.scalar(select(func.clock_timestamp()))
    if prior:
        if prior.recipient_id != other.account_id or prior.intent != body.intent:
            raise HTTPException(409, "request_conflict")
        return view(prior, actor.account_id, partner, now)
    if db.get(Partnership, tuple(sorted((current[2].person_id, person.person_id)))):
        raise HTTPException(409, "already_partners")
    ids = [account.account_id for account in pair]
    pending = db.scalar(
        select(Invitation).where(
            Invitation.sender_id.in_(ids),
            Invitation.recipient_id.in_(ids),
            Invitation.status == "pending",
        )
    )
    if pending and expired(pending, now):
        # 旧记录保留，先释放同一对账号的待处理唯一索引。
        pending.status = "expired"
        db.flush()
    elif pending:
        if pending.sender_id == actor.account_id:
            raise HTTPException(409, "already_invited")
        return view(pending, actor.account_id, partner, now)
    invite = Invitation(
        sender_id=actor.account_id,
        recipient_id=other.account_id,
        request_id=body.request_id,
        intent=body.intent,
        created_at=now,
        expires_at=now + INVITATION_LIFETIME,
    )
    db.add(invite)
    db.flush()
    result = view(invite, actor.account_id, partner, now)
    db.commit()
    return result


class SentMatch(Model):
    items: list[PartnerInvitation]


class SentDetail(PartnerLookup):
    invitation_id: UUID


@router.post("/partner-invitations/sent", operation_id="findSent")
def find_sent(body: PartnerLookup, current: Current, db: DB) -> SentMatch:
    return sent_match(db, current[1].account_id, body.yangyang_id)


@router.post("/partner-invitations/sent/detail", operation_id="sentDetail")
def sent_detail(body: SentDetail, current: Current, db: DB) -> SentMatch:
    return sent_match(db, current[1].account_id, body.yangyang_id, body.invitation_id)


def sent_match(db: Session, actor: UUID, public_id: str, original: UUID | None = None):
    query = (
        select(Invitation, Account, Person, func.statement_timestamp())
        .select_from(Invitation)
        .join(Account, Invitation.recipient_id == Account.account_id)
        .join(Person, Person.account_id == Account.account_id)
        .where(
            Invitation.sender_id == actor,
            Invitation.status == "pending",
            Invitation.expires_at > func.statement_timestamp(),
            Account.active,
            Account.public_id == public_id,
        )
    )
    if original is not None:
        query = query.where(Invitation.invitation_id == original)
    return SentMatch(
        items=[
            view(invite, actor, profile(account, person), now)
            for invite, account, person, now in db.execute(query)
        ]
    )


@router.get("/partner-invitations", operation_id="myInvitations")
def invitations(current: Current, db: DB) -> InvitationList:
    actor = current[1].account_id
    query = (
        select(Invitation, Account, Person, func.statement_timestamp())
        .select_from(Invitation)
        .join(
            Account,
            or_(
                Invitation.sender_id == Account.account_id,
                Invitation.recipient_id == Account.account_id,
            ),
        )
        .join(Person, Person.account_id == Account.account_id)
        .where(
            or_(Invitation.sender_id == actor, Invitation.recipient_id == actor),
            Account.account_id != actor,
            Account.active,
        )
        .order_by(Invitation.created_at.desc())
    )
    # 只读时直接依据数据库时钟展示过期结果，旧客户端仍只读 items。
    result = InvitationList(items=[], history=[])
    for invite, account, person, now in db.execute(query):
        item = view(invite, actor, profile(account, person), now)
        if item.status == "pending":
            result.items.append(item)
        else:
            result.history.append(item)
    return result


class InvitationAction(Model):
    invitation_id: UUID


class FamilyMember(Model):
    profile: Profile
    avatar: str = Field(default="", exclude_if=lambda value: value == "")
    avatar_photo: str = Field(default="", exclude_if=lambda value: value == "")
    relation: Literal["me", "partner", "member", "elder", "parent"]


class FamilyOverview(Model):
    family_id: UUID
    name: str
    members: list[FamilyMember]
    roster_version: int
    children: list[ChildSummary]


class FamilyList(Model):
    items: list[FamilyOverview]


def overview(
    db: Session,
    home: Family,
    me: tuple[Account, Person],
    partner: tuple[Account, Person] | None,
    ended=False,
    *,
    trusted=False,
) -> FamilyOverview:
    def member(account, person, relation):
        return FamilyMember(
            profile=profile(account, person),
            avatar=person.family_avatar or "",
            avatar_photo=(person.family_avatar_photo or "")
            if not ended or relation == "me"
            else "",
            relation=relation,
        )

    adults = (
        [member(*partner, "member" if ended else "partner")]
        if partner
        else [
            member(a, p, "parent")
            for a, p in db.execute(
                select(Account, Person)
                .join(Person)
                .where(
                    Account.active,
                    Account.public_id != me[0].public_id,
                    Person.person_id.in_(
                        select(ParentLink.parent_id).where(ParentLink.family_id == home.family_id)
                    ),
                )
                .order_by(Person.nickname, Person.person_id)
            )
        ]
    )
    relatives = db.execute(
        select(Account, Person)
        .join(Person)
        .where(
            Account.active,
            Person.person_id.in_(
                select(ElderLink.elder_id).where(ElderLink.family_id == home.family_id)
            ),
        )
        .order_by(Person.nickname, Person.person_id)
    ).all()
    return FamilyOverview(
        roster_version=home.roster_version,
        children=children_for(db, home, profile(*me), trusted=trusted),
        family_id=home.family_id,
        name=home.name,
        members=[
            member(*me, "me"),
            *adults,
            *(member(acct, person, "elder") for acct, person in relatives),
        ],
    )


@router.get("/families", operation_id="myFamilies")
def families(current: Current, db: DB) -> FamilyList:
    _, actor, person = current
    # 两个关系端点都通过成员外键约束。按当前档案限定家庭后，只读取对端的公开资料。
    stmt = (
        select(Family, Account, Person, Partnership.ended_at)
        .join_from(Family, Partnership, Partnership.family_id == Family.family_id)
        .join(
            Person,
            or_(
                Person.person_id == Partnership.first_id, Person.person_id == Partnership.second_id
            ),
        )
        .join(Account, Account.account_id == Person.account_id)
        .where(
            or_(
                Partnership.first_id == person.person_id, Partnership.second_id == person.person_id
            ),
            Person.person_id != person.person_id,
            Account.active,
        )
        .order_by(Family.created_at.desc())
    )
    me = (actor, person)
    solo = (
        select(Family)
        .join(Membership, Membership.family_id == Family.family_id)
        .where(
            ~Family.family_id.in_(select(Partnership.family_id)),
            Membership.person_id == person.person_id,
            Membership.manages_roster,
        )
        .order_by(Family.created_at.desc())
    )
    return FamilyList(
        items=[
            overview(db, home, me, (a, p), end is not None, trusted=current[0].trusted)
            for home, a, p, end in db.execute(stmt)
        ]
        + [overview(db, home, me, None, trusted=current[0].trusted) for home in db.scalars(solo)]
    )


def lock_invitation(db: Session, invitation_id: UUID, actor: Account, *, as_sender: bool = False):
    # 先确定参与人，再按与发起邀请一致的顺序锁定账号，最后锁定邀请、重新读取状态。
    own, other = Invitation.recipient_id, Invitation.sender_id
    if as_sender:
        own, other = other, own
    other_id = db.scalar(
        select(other).where(Invitation.invitation_id == invitation_id, own == actor.account_id)
    )
    if other_id is None:
        raise HTTPException(404, "invitation_unavailable")
    accounts = db.execute(
        select(Account, Person)
        .join(Person)
        .where(Account.account_id.in_([other_id, actor.account_id]))
        .order_by(Account.account_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).all()
    if not actor.active:
        raise HTTPException(401, "sign_in_required")
    if len(accounts) != 2 or not all(account.active for account, _ in accounts):
        raise HTTPException(409, "partner_unavailable")
    invite = db.scalar(
        select(Invitation)
        .where(
            Invitation.invitation_id == invitation_id,
            other == other_id,
            own == actor.account_id,
        )
        .with_for_update()
    )
    if invite is None:
        raise HTTPException(404, "invitation_unavailable")
    now = db.scalar(select(func.clock_timestamp()))
    if expired(invite, now):
        invite.status = "expired"
        db.commit()
        raise HTTPException(409, "invitation_expired")
    if invite.status == "expired":
        raise HTTPException(409, "invitation_expired")
    return invite, {a.account_id: (a, p) for a, p in accounts}, now


def close_invitation(
    db: Session, actor: Account, invitation_id: UUID, decision: Literal["declined", "withdrawn"]
) -> PartnerInvitation:
    withdrawing = decision == "withdrawn"
    invite, accounts, now = lock_invitation(db, invitation_id, actor, as_sender=withdrawing)
    if invite.status not in ("pending", decision):
        raise HTTPException(409, "invitation_unavailable")
    invite.status = decision
    other_id = invite.recipient_id if withdrawing else invite.sender_id
    result = view(invite, actor.account_id, profile(*accounts[other_id]), now)
    db.commit()
    return result


@router.post("/partner-invitations/decline", operation_id="declinePartner")
def decline(body: InvitationAction, current: Current, db: DB) -> PartnerInvitation:
    return close_invitation(db, current[1], body.invitation_id, "declined")


@router.post("/partner-invitations/withdraw", operation_id="withdrawPartner")
def withdraw(body: InvitationAction, current: Current, db: DB) -> PartnerInvitation:
    return close_invitation(db, current[1], body.invitation_id, "withdrawn")


@router.post("/partner-invitations/accept", operation_id="acceptPartner")
def accept(body: InvitationAction, current: Current, db: DB) -> FamilyOverview:
    actor = current[1]
    invite, accounts, _ = lock_invitation(db, body.invitation_id, actor)
    me = accounts[actor.account_id]
    other = accounts[invite.sender_id]
    first, second = sorted(p.person_id for _, p in accounts.values())
    require_new_home(db, me[1], other[1])
    link = db.get(Partnership, (first, second), with_for_update=True)
    if (
        invite.status == "accepted"
        and link
        and not link.ended_at
        and link.invitation_id == invite.invitation_id
    ):
        return overview(db, db.get(Family, link.family_id), me, other)
    if invite.status != "pending" or invite.intent != "new_family" or link:
        raise HTTPException(409, "invitation_unavailable")

    home = Family()
    db.add(home)
    db.flush()
    db.add_all(
        Membership(family_id=home.family_id, person_id=person_id, manages_roster=True)
        for person_id in (first, second)
    )
    db.flush()
    db.add(
        Partnership(
            first_id=first,
            second_id=second,
            family_id=home.family_id,
            invitation_id=invite.invitation_id,
        )
    )
    invite.status = "accepted"
    result = overview(db, home, me, other)
    db.commit()
    return result


class PartnershipAction(Model):
    family_id: UUID
    roster_version: int
    action: Literal["preview", "stop", "end"]


class PartnershipState(Model):
    outgoing: str
    incoming: str
    roster_version: int


@router.post("/partnership", operation_id="managePartnership")
def manage_partnership(body: PartnershipAction, current: Current, db: DB) -> PartnershipState:
    me = current[2].person_id
    home = db.get(Family, body.family_id, with_for_update=True)
    pair = db.scalar(
        select(Partnership)
        .where(
            Partnership.family_id == body.family_id,
            (Partnership.first_id == me) | (Partnership.second_id == me),
        )
        .with_for_update()
    )
    if not home or not pair or not db.get(Membership, (home.family_id, me)):
        raise HTTPException(404, "partnership_unavailable")
    first = pair.first_id == me
    if body.action != "preview":
        if home.roster_version != body.roster_version or pair.ended_at:
            raise HTTPException(409, "partnership_changed")
        now = db.scalar(select(func.clock_timestamp()))
        if body.action == "end":
            pair.ended_at = now
            db.execute(delete(WeddingVote).where(WeddingVote.relation == pair.invitation_id))
        elif first:
            pair.first_stopped = pair.first_stopped or now
        else:
            pair.second_stopped = pair.second_stopped or now
        revoke = update(CoupleGrant).where(
            CoupleGrant.family == home.family_id,
            CoupleGrant.relation == pair.invitation_id,
            CoupleGrant.access != "revoked",
        )
        if body.action == "stop":
            revoke = revoke.where(
                CoupleGrant.sender == db.get(Membership, (home.family_id, me)).member_ref
            )
        db.execute(revoke.values(access="revoked", preview=b"", version=CoupleGrant.version + 1))
        home.roster_version += 1

    def status(is_first):
        if pair.ended_at:
            return "ended"
        return "stopped" if (pair.first_stopped if is_first else pair.second_stopped) else "active"

    result = PartnershipState(
        outgoing=status(first), incoming=status(not first), roster_version=home.roster_version
    )
    db.commit()
    return result


class PersonalMark(Model):
    story: UUID
    archived: bool
    version: int = Field(ge=0, lt=2147483647)


class ArchiveChange(PersonalMark):
    owner: str


class ArchivePair(Model):
    family: UUID
    relation: UUID


class PersonalArchive(Model):
    owner: str
    trusted: bool
    ended: list[ArchivePair]
    active: list[ArchivePair]
    items: list[PersonalMark]


@router.get("/personal-archive", operation_id="personalArchive")
def personal_archive(current: Current, db: DB) -> PersonalArchive:
    _, account, person = current
    me = person.person_id
    pairs = db.execute(
        select(Partnership.family_id, Partnership.invitation_id, Partnership.ended_at)
        .where((Partnership.first_id == me) | (Partnership.second_id == me))
        .order_by(Partnership.invitation_id)
    ).all()
    return PersonalArchive(
        owner=account.public_id,
        trusted=current[0].trusted,
        ended=[ArchivePair(family=f, relation=r) for f, r, end in pairs if end is not None],
        active=[ArchivePair(family=f, relation=r) for f, r, end in pairs if end is None],
        items=[
            PersonalMark(story=r.story, archived=r.archived, version=r.version)
            for r in db.scalars(select(ArchiveMark).where(ArchiveMark.owner == me))
        ]
        if current[0].trusted
        else [],
    )


@router.post("/personal-archive", operation_id="markPersonal")
def mark_personal(body: ArchiveChange, current: Current, db: DB) -> PersonalMark:
    if not current[0].trusted or body.owner != current[1].public_id:
        raise HTTPException(409, "trusted_device_required")
    # Lock the owner even for the first insert. A marker never grants access to a story.
    me = current[2].person_id
    db.scalar(select(Person.person_id).where(Person.person_id == me).with_for_update())
    row = db.get(ArchiveMark, (me, body.story))
    if (row.version if row else 0) != body.version:
        raise HTTPException(409, "archive_changed")
    if not row:
        row = ArchiveMark(owner=me, story=body.story)
        db.add(row)
    row.archived = body.archived
    row.version = body.version + 1
    result = PersonalMark(story=row.story, archived=row.archived, version=row.version)
    db.commit()
    return result
